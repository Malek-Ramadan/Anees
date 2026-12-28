// Fixed widths for the 40-block Qwen4-35B-A3B IQ3 checkpoint.
// Every projection loops over the columns once and reuses them for B consecutive positions.
inline float sigmoid(float x) { return 1.f/(1.f+exp(-x)); }
inline float silu(float x) { return x*sigmoid(x); }

template<int B, bool BF>
inline void product(device const uchar *raw, device const float4 *x, device float *out,
                    uint2 shape, uint row, uint lane) {
    const uint width = shape.x, rows = shape.y;
    float sums[B] = {};
    for (uint j = lane*8; j < width; j += 256) {
        float4 a,b;
        float scale;
        if (BF) {
            device const bfloat4 *v = (device const bfloat4 *)raw + (row*width+j)/4;
            a = float4(v[0]); b = float4(v[1]); scale = 1.f;
        } else {
            device const block_q8_0 &blk = ((device const block_q8_0 *)raw)[(row*width+j)/32];
            device const packed_char4 *v = (device const packed_char4 *)(blk.qs+(j%32));
            a = float4(char4(v[0])); b = float4(char4(v[1])); scale = float(blk.d);
        }
        #pragma unroll
        for (int i=0; i<B; ++i) {
            const uint k = (i*width+j)/4;
            sums[i] += scale*(dot(a,x[k])+dot(b,x[k+1]));
        }
    }
    #pragma unroll
    for (int i=0; i<B; ++i) {
        float v = simd_sum(sums[i]);
        if (!lane) out[i*rows+row]=v;
    }
}
#define PROJ(name,B,BF) kernel void name(device const uchar *w [[buffer(0)]], \
    device const float4 *x [[buffer(1)]], device float *dst [[buffer(2)]], \
    constant uint2 &shape [[buffer(3)]], uint i [[thread_position_in_grid]]) { \
    product<B,BF>(w,x,dst,shape,i/32,i%32); }
#define TWO(n) PROJ(q8_##n,n,false) PROJ(bf_##n,n,true)
TWO(1) TWO(2) TWO(3) TWO(4) TWO(5) TWO(6) TWO(7) TWO(8)

// Optimized coalesced multi-row projections (NQ=8, 4 lanes per Q8_0 block):
// - B==1 Q8: 1 row/sg (4/tg) saturates M4 Pro at 250-324 GB/s without register spill.
// - B==1 BF: 4 rows/sg (16/tg) gives 1.21-1.47x speedup via 4x x reuse.
// - B==2..4: 2 rows/sg (8/tg) reuses weights across B tokens AND x across 2 rows.
// - B>=5: 1 row/sg (4/tg) reuses weights across B tokens without register spills.
template<int B, bool BF>
inline void product_v2(device const uchar *raw, device const float4 *x, device float *out,
                       uint2 shape, uint sg_global, uint lane) {
    const uint width = shape.x, rows = shape.y;
    const uint w4 = width >> 2;
    const uint bpr = width >> 5;
    if (B == 1 && !BF) {
        if (sg_global >= rows) return;
        product<1, false>(raw, x, out, shape, sg_global, lane);
        return;
    }
    if (B == 1) {
        const uint row0 = sg_global * 4;
        if (row0 >= rows) return;
        const uint r1 = min(row0 + 1, rows - 1);
        const uint r2 = min(row0 + 2, rows - 1);
        const uint r3 = min(row0 + 3, rows - 1);
        float4 sums = 0.f;
        if (!BF) {
            device const block_q8_0 *w = (device const block_q8_0 *)raw;
            const uint off = (lane & 3) * 8;
            for (uint j = lane * 8; j < width; j += 256) {
                const uint k = j >> 2;
                const float4 x0 = x[k], x1 = x[k + 1];
                const uint ib = j >> 5;
                device const block_q8_0 &b0 = w[row0 * bpr + ib];
                device const block_q8_0 &b1 = w[r1 * bpr + ib];
                device const block_q8_0 &b2 = w[r2 * bpr + ib];
                device const block_q8_0 &b3 = w[r3 * bpr + ib];
                device const packed_char4 *q0 = (device const packed_char4 *)(b0.qs + off);
                device const packed_char4 *q1 = (device const packed_char4 *)(b1.qs + off);
                device const packed_char4 *q2 = (device const packed_char4 *)(b2.qs + off);
                device const packed_char4 *q3 = (device const packed_char4 *)(b3.qs + off);
                sums.x += float(b0.d) * (dot(float4(char4(q0[0])), x0) + dot(float4(char4(q0[1])), x1));
                sums.y += float(b1.d) * (dot(float4(char4(q1[0])), x0) + dot(float4(char4(q1[1])), x1));
                sums.z += float(b2.d) * (dot(float4(char4(q2[0])), x0) + dot(float4(char4(q2[1])), x1));
                sums.w += float(b3.d) * (dot(float4(char4(q3[0])), x0) + dot(float4(char4(q3[1])), x1));
            }
        } else {
            device const bfloat4 *w = (device const bfloat4 *)raw;
            for (uint j = lane * 8; j < width; j += 256) {
                const uint k = j >> 2;
                const float4 x0 = x[k], x1 = x[k + 1];
                device const bfloat4 *v0 = w + row0 * w4 + k;
                device const bfloat4 *v1 = w + r1 * w4 + k;
                device const bfloat4 *v2 = w + r2 * w4 + k;
                device const bfloat4 *v3 = w + r3 * w4 + k;
                sums.x += dot(float4(v0[0]), x0) + dot(float4(v0[1]), x1);
                sums.y += dot(float4(v1[0]), x0) + dot(float4(v1[1]), x1);
                sums.z += dot(float4(v2[0]), x0) + dot(float4(v2[1]), x1);
                sums.w += dot(float4(v3[0]), x0) + dot(float4(v3[1]), x1);
            }
        }
        const float4 v = simd_sum(sums);
        if (!lane) {
            out[row0] = v.x;
            if (row0 + 1 < rows) out[row0 + 1] = v.y;
            if (row0 + 2 < rows) out[row0 + 2] = v.z;
            if (row0 + 3 < rows) out[row0 + 3] = v.w;
        }
        return;
    }

    if (B <= 4) {
        const uint row0 = sg_global * 2;
        if (row0 >= rows) return;
        const uint row1 = min(row0 + 1, rows - 1);
        float sums0[B] = {};
        float sums1[B] = {};
        if (!BF) {
            device const block_q8_0 *w = (device const block_q8_0 *)raw;
            const uint off = (lane & 3) * 8;
            for (uint j = lane * 8; j < width; j += 256) {
                const uint ib = j >> 5, k0 = j >> 2;
                device const block_q8_0 &b0 = w[row0 * bpr + ib];
                device const block_q8_0 &b1 = w[row1 * bpr + ib];
                device const packed_char4 *q0 = (device const packed_char4 *)(b0.qs + off);
                device const packed_char4 *q1 = (device const packed_char4 *)(b1.qs + off);
                const float d0 = float(b0.d), d1 = float(b1.d);
                const float4 a0 = float4(char4(q0[0])), a1 = float4(char4(q0[1]));
                const float4 c0 = float4(char4(q1[0])), c1 = float4(char4(q1[1]));
                #pragma unroll
                for (int i = 0; i < B; ++i) {
                    const uint k = i * w4 + k0;
                    const float4 x0 = x[k], x1 = x[k + 1];
                    sums0[i] += d0 * (dot(a0, x0) + dot(a1, x1));
                    sums1[i] += d1 * (dot(c0, x0) + dot(c1, x1));
                }
            }
        } else {
            device const bfloat4 *w = (device const bfloat4 *)raw;
            for (uint j = lane * 8; j < width; j += 256) {
                const uint k0 = j >> 2;
                device const bfloat4 *v0 = w + row0 * w4 + k0;
                device const bfloat4 *v1 = w + row1 * w4 + k0;
                const float4 a0 = float4(v0[0]), a1 = float4(v0[1]);
                const float4 c0 = float4(v1[0]), c1 = float4(v1[1]);
                #pragma unroll
                for (int i = 0; i < B; ++i) {
                    const uint k = i * w4 + k0;
                    const float4 x0 = x[k], x1 = x[k + 1];
                    sums0[i] += dot(a0, x0) + dot(a1, x1);
                    sums1[i] += dot(c0, x0) + dot(c1, x1);
                }
            }
        }
        #pragma unroll
        for (int i = 0; i < B; ++i) {
            const float2 v = simd_sum(float2(sums0[i], sums1[i]));
            if (!lane) {
                out[i * rows + row0] = v.x;
                if (row0 + 1 < rows) out[i * rows + row0 + 1] = v.y;
            }
        }
        return;
    }

    // B >= 5: 1 row per simdgroup keeps register count low while reusing weights B times.
    if (sg_global >= rows) return;
    product<B, BF>(raw, x, out, shape, sg_global, lane);
}
#define PROJ_V2(name,B,BF) kernel void name(device const uchar *w [[buffer(0)]], \
    device const float4 *x [[buffer(1)]], device float *dst [[buffer(2)]], \
    constant uint2 &shape [[buffer(3)]], uint i [[thread_position_in_grid]]) { \
    product_v2<B,BF>(w,x,dst,shape,i/32,i%32); }
#define TWO_V2(n) PROJ_V2(q8v2_##n,n,false) PROJ_V2(bfv2_##n,n,true)
TWO_V2(1) TWO_V2(2) TWO_V2(3) TWO_V2(4) TWO_V2(5) TWO_V2(6) TWO_V2(7) TWO_V2(8)

// 2D-tiled simdgroup_float8x8 GEMM for prompt prefill (64 rows x 32 tokens, BK=32).
// Reads each dense weight block once per 32 tokens and runs on Apple GPU matrix units.
template<bool BF>
inline void sgemm_64x32_impl(
        device const uchar *raw, device const float *x, device float *out,
        uint4 shape, uint2 tgid, uint tid, ushort sg,
        threadgroup float *shW, threadgroup float *shX) {
    const uint width = shape.x, rows = shape.y, n = shape.z;
    const uint kSteps = width >> 5;
    const uint row0 = tgid.x * 64;
    const uint tok0 = tgid.y * 32;
    if (row0 >= rows || tok0 >= n) return;

    const uint sg_r = (sg >> 1) * 32;
    const uint sg_c = (sg & 1) * 16;
    simdgroup_float8x8 acc[4][2];
    #pragma unroll
    for (int i = 0; i < 4; ++i)
        #pragma unroll
        for (int j = 0; j < 2; ++j)
            acc[i][j] = make_filled_simdgroup_matrix<float, 8, 8>(0.f);

    const uint wr = tid >> 2;
    const uint wk = (tid & 3) * 8;
    const uint xt = tid >> 2;
    const uint xk = (tid & 3) * 8;
    const uint gTok = tok0 + xt;

    for (uint kb = 0; kb < kSteps; ++kb) {
        #pragma unroll
        for (uint halfR = 0; halfR < 2; ++halfR) {
            const uint lr = wr + halfR * 32;
            const uint gr = row0 + lr;
            if (gr < rows) {
                float4 a, b;
                if (BF) {
                    device const bfloat4 *v = (device const bfloat4 *)raw + (gr * width + kb * 32 + wk) / 4;
                    a = float4(v[0]); b = float4(v[1]);
                } else {
                    device const block_q8_0 &blk = ((device const block_q8_0 *)raw)[gr * kSteps + kb];
                    const float d = float(blk.d);
                    device const packed_char4 *q = (device const packed_char4 *)(blk.qs + wk);
                    a = float4(char4(q[0])) * d; b = float4(char4(q[1])) * d;
                }
                shW[lr * 36 + wk + 0] = a.x; shW[lr * 36 + wk + 1] = a.y;
                shW[lr * 36 + wk + 2] = a.z; shW[lr * 36 + wk + 3] = a.w;
                shW[lr * 36 + wk + 4] = b.x; shW[lr * 36 + wk + 5] = b.y;
                shW[lr * 36 + wk + 6] = b.z; shW[lr * 36 + wk + 7] = b.w;
            } else {
                #pragma unroll
                for (uint u = 0; u < 8; ++u) shW[lr * 36 + wk + u] = 0.f;
            }
        }
        if (gTok < n) {
            device const float4 *xp = (device const float4 *)(x + gTok * width + kb * 32 + xk);
            const float4 a = xp[0], b = xp[1];
            shX[(xk + 0) * 36 + xt] = a.x; shX[(xk + 1) * 36 + xt] = a.y;
            shX[(xk + 2) * 36 + xt] = a.z; shX[(xk + 3) * 36 + xt] = a.w;
            shX[(xk + 4) * 36 + xt] = b.x; shX[(xk + 5) * 36 + xt] = b.y;
            shX[(xk + 6) * 36 + xt] = b.z; shX[(xk + 7) * 36 + xt] = b.w;
        } else {
            #pragma unroll
            for (uint u = 0; u < 8; ++u) shX[(xk + u) * 36 + xt] = 0.f;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        #pragma unroll
        for (uint k = 0; k < 32; k += 8) {
            simdgroup_float8x8 b0, b1;
            simdgroup_load(b0, shX + k * 36 + (sg_c + 0), 36);
            simdgroup_load(b1, shX + k * 36 + (sg_c + 8), 36);
            #pragma unroll
            for (uint i = 0; i < 4; ++i) {
                simdgroup_float8x8 a;
                simdgroup_load(a, shW + (sg_r + i * 8) * 36 + k, 36);
                simdgroup_multiply_accumulate(acc[i][0], a, b0, acc[i][0]);
                simdgroup_multiply_accumulate(acc[i][1], a, b1, acc[i][1]);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    #pragma unroll
    for (uint i = 0; i < 4; ++i) {
        simdgroup_store(acc[i][0], shW + (sg_r + i * 8) * 36 + (sg_c + 0), 36);
        simdgroup_store(acc[i][1], shW + (sg_r + i * 8) * 36 + (sg_c + 8), 36);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (gTok < n) {
        #pragma unroll
        for (uint halfR = 0; halfR < 2; ++halfR) {
            const uint rBase = halfR * 32 + wk;
            #pragma unroll
            for (uint u = 0; u < 8; ++u) {
                const uint r = rBase + u;
                if (row0 + r < rows) out[gTok * rows + (row0 + r)] = shW[r * 36 + xt];
            }
        }
    }
}

kernel void q8_sgemm(device const uchar *w [[buffer(0)]], device const float *x [[buffer(1)]],
                     device float *dst [[buffer(2)]], constant uint4 &shape [[buffer(3)]],
                     uint2 tgid [[threadgroup_position_in_grid]],
                     uint tid [[thread_index_in_threadgroup]],
                     ushort sg [[simdgroup_index_in_threadgroup]]) {
    threadgroup float shW[64 * 36];
    threadgroup float shX[32 * 36];
    sgemm_64x32_impl<false>(w, x, dst, shape, tgid, tid, sg, shW, shX);
}

kernel void bf_sgemm(device const uchar *w [[buffer(0)]], device const float *x [[buffer(1)]],
                     device float *dst [[buffer(2)]], constant uint4 &shape [[buffer(3)]],
                     uint2 tgid [[threadgroup_position_in_grid]],
                     uint tid [[thread_index_in_threadgroup]],
                     ushort sg [[simdgroup_index_in_threadgroup]]) {
    threadgroup float shW[64 * 36];
    threadgroup float shX[32 * 36];
    sgemm_64x32_impl<true>(w, x, dst, shape, tgid, tid, sg, shW, shX);
}

// One simdgroup owns a complete residual stream. 32 lanes x 16 float4 = 2048.
inline float rms2048(device const float4 *x, uint lane) {
    float sum=0;
    for(uint k=lane;k<512;k+=32) sum+=dot(x[k],x[k]);
    return rsqrt(simd_sum(sum)/2048.f+1e-6f);
}
kernel void group_norm(device const float4 *x [[buffer(0)]], device const float4 *w [[buffer(1)]],
                       device float4 *y [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    const uint stream=i/32,lane=i%32;
    uint base=stream*512;
    float inv=rms2048(x+base,lane);
    for(uint k=lane;k<512;k+=32) y[base+k]=(x[base+k]*inv)*w[(stream%4)*512+k];
}
kernel void hc_low(device const float *p [[buffer(0)]], device float *lo [[buffer(1)]],
                   constant uint &width [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    lo[i]=silu(p[(i/256)*width+i%256]*.25f);
}
kernel void hc_mix(device const float *x [[buffer(0)]],device const float *gate [[buffer(1)]],
                   device float *mixed [[buffer(2)]],uint i [[thread_position_in_grid]]) {
    const uint base=(i/2048)*8192+i%2048;
    float v=0;
    for(uint j=base;j<base+8192;j+=2048) v+=x[j]*sigmoid(gate[j]);
    mixed[i]=v*.25f;
}
kernel void inject(device float *res [[buffer(0)]], device const float *y [[buffer(1)]],
                   device const float *lo [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    const uint p=i/8192,h=(i/2048)%4;
    res[i]+=y[p*2048+i%2048]*(2.f*sigmoid(.25f*lo[p*260+256+h]));
}

// Normalized key-query gate, value broadcast and convolution input in one pass.
kernel void ple_gate(device const float4 *res [[buffer(0)]], device const float4 *key [[buffer(1)]],
                     device const float4 *value [[buffer(2)]], device const float4 *wq [[buffer(3)]],
                     device const float4 *wk [[buffer(4)]], device const float4 *wc [[buffer(5)]],
                     device float4 *gated [[buffer(6)]], device float4 *hist [[buffer(7)]],
                     constant uint &pos [[buffer(8)]], uint i [[thread_position_in_grid]]) {
    uint stream=i/32, h=stream%4, p=stream/4, lane=i%32;
    const uint base=stream*512;
    const float nq=rms2048(res+base,lane), nk=rms2048(key+base,lane);
    float dotp=0.f;
    for(uint j=lane;j<512;j+=32)
        dotp+=dot(res[base+j]*nq*wq[h*512+j],key[base+j]*nk*wk[h*512+j]);
    float s=simd_sum(dotp)*rsqrt(2048.f);
    const float gate=sigmoid(sign(s)*sqrt(max(abs(s),1e-6f)));
    float norm=0.f;
    for(uint j=lane;j<512;j+=32) {
        float4 v=value[p*512+j]*gate;
        gated[base+j]=v;
        norm+=dot(v,v);
    }
    float inv=rsqrt(simd_sum(norm)/2048.f+1.e-6f);
    for(uint j=lane;j<512;j+=32)
        hist[((pos+p)%32)*2048+h*512+j]=((value[p*512+j]*gate)*inv)*wc[h*512+j];
}
kernel void ple_conv(device float *res [[buffer(0)]],device const float *gated [[buffer(1)]],
                     device const float *hist [[buffer(2)]],device const bfloat4 *conv [[buffer(3)]],
                     constant uint &pos [[buffer(4)]],uint i [[thread_position_in_grid]]) {
    const int p=pos+i/8192; const uint j=i%8192;
    float v=0.f; float4 w=float4(conv[j]);
    for (int k=0;k<4;++k) {
        int t=p-9+k*3;
        if(t>=0) v+=hist[(t%32)*8192+j]*w[k];
    }
    res[i]+=gated[i]+silu(v);
}

// The proposer has its own single block. Normalize and join target residuals and shifted token embeddings.
kernel void join_mtp(device const float4 *hidden [[buffer(0)]], device const float4 *embedding [[buffer(1)]],
                     device const float4 *wn [[buffer(2)]], device const float4 *we [[buffer(3)]],
                     device float4 *paired [[buffer(4)]], uint i [[thread_position_in_grid]]) {
    const uint s=i/32,lane=i%32,offset=s*512;
    float ni=rms2048(hidden+offset,lane), ei=rms2048(embedding+offset,lane);
    for(uint j=lane;j<512;j+=32){
        paired[s*1024+j]     = embedding[offset+j]*ei*we[j];
        paired[s*1024+j+512] = hidden[offset+j]*ni*wn[(s%4)*512+j];
    }
}
