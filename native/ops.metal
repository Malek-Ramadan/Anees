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
