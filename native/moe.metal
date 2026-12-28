// Qwen4-35B-A3B. Input and output are contiguous float rows. Tensor weights
// start at their original GGUF offsets. One expert slot per rank, shared last.
// Requires the Metal declarations and tables of iq-tables.metal, sigmoid and silu.
//
// kernel               threadgroups    threads     output
// moe_router           (65, B, 1)         128      logits[B,257]
// moe_top8             (B, 1, 1)           32      ids[B,8] (uint), weights[B,9]
// moe_gate_up          (128, 9, B)         64      mid[B,9,512]
// moe_down             (256, 9, B)         64      projected[B,9,2048]
// moe_sum              (4, B, 1)          128      out[B,2048]
//
// All groups are 1D
// internally and the SIMD width is 32. No threadgroup storage is needed.

kernel void moe_router(
        device const float4 * x           [[buffer(0)]],
        device const float4 * router      [[buffer(1)]],
        device const float4 * shared_gate [[buffer(2)]],
        device float * logits             [[buffer(3)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    const uint row = 4 * gid.x + sg;
    if (row > 256) return;
    device const float4 * w = row == 256 ? shared_gate : router + row * 512;
    x += gid.y * 512;
    float4 acc = 0;
    #pragma unroll
    for (uint i = 0; i < 16; ++i) {
        const uint col = 32 * i + lane;
        acc += x[col] * w[col];
    }
    const float value = simd_sum((acc.x + acc.y) + (acc.z + acc.w));
    if (lane == 0) logits[gid.y * 257 + row] = value;
}

inline void moe_top8_impl(device const float *logits, device uint *ids,
        device float *weights, device atomic_uint *error, uint3 gid, ushort lane) {
    logits += gid.x * 257;
    ids += gid.x * 8;
    weights += gid.x * 9;
    // Top-k is monotone under softmax. The all-expert denominator cancels
    // when the selected weights are renormalized. Ties favor the lower id.
    float c[8];
    #pragma unroll
    for (uint i = 0; i < 8; ++i) c[i] = logits[lane + 32 * i];
    float selected = 0;
    for (uint rank = 0; rank < 8; ++rank) {
        float peak = c[0];
        uint index = lane;
        #pragma unroll
        for (uint i = 1; i < 8; ++i) {
            if (c[i] > peak) {
                peak = c[i];
                index = lane + 32 * i;
            }
        }
        const float best = simd_max(peak);
        const uint winner = simd_min(peak == best ? index : 256u);
        if (lane == rank) {
            selected = best;
            // Streaming validates IDs on the CPU. A preloaded batch skips
            // that handoff, so guard every index here and reject the batch
            // at completion. Check float bits even under Metal fast math.
            if (error && (winner >= 256u || (as_type<uint>(best) & 0x7f800000u) == 0x7f800000u)) {
                atomic_store_explicit(error, 1u, memory_order_relaxed);
                ids[rank] = 0;
            } else ids[rank] = winner;
        }
        #pragma unroll
        for (uint i = 0; i < 8; ++i) {
            if (lane + 32 * i == winner) c[i] = -INFINITY;
        }
    }
    const float top = simd_broadcast_first(selected);
    const float p = lane < 8 ? exp(selected - top) : 0.0f;
    const float denom = simd_sum(p);
    if (lane < 8) weights[lane] = p / denom;
    if (lane == 8) weights[8] = sigmoid(logits[256]);
}

kernel void moe_top8(
        device const float *logits [[buffer(0)]], device uint *ids [[buffer(1)]],
        device float *weights [[buffer(2)]], uint3 gid [[threadgroup_position_in_grid]],
        ushort lane [[thread_index_in_simdgroup]]) {
    moe_top8_impl(logits,ids,weights,nullptr,gid,lane);
}

kernel void moe_top8_direct(
        device const float *logits [[buffer(0)]], device uint *ids [[buffer(1)]],
        device float *weights [[buffer(2)]], device atomic_uint *error [[buffer(3)]],
        uint3 gid [[threadgroup_position_in_grid]], ushort lane [[thread_index_in_simdgroup]]) {
    moe_top8_impl(logits,ids,weights,error,gid,lane);
}

// Grid values are positive bytes, so subtraction cannot borrow across lanes.
// A negative entry maps g to ~(g - 1), then the signed bytes widen to F32.
inline float4 moe_signed_grid(uint grid, uint mask) {
    return float4(as_type<char4>((grid - (mask & 0x01010101u)) ^ mask));
}

inline float moe_xxs_32(device const block_iq3_xxs & block, uint chunk,
                        thread const float4 * a) {
    device const uchar * q = block.qs + 8 * chunk;
    // Each XXS block is 98 bytes. Read the scale/sign word at 2-byte alignment.
    device const ushort * sc = (device const ushort *)(block.qs + 64 + 4 * chunk);
    const uint meta = uint(sc[0]) | (uint(sc[1]) << 16);
    const float d = float(block.d) * (0.5f + float(meta >> 28));
    float2 acc = 0;
    #pragma unroll
    for (uint i = 0; i < 4; ++i) {
        const uint2 mask = as_type<uint2>(ksigns64[(meta >> (7 * i)) & 127]);
        acc.x += dot(a[i * 2],     moe_signed_grid(iq3xxs_grid[q[i * 2]],     mask.x));
        acc.y += dot(a[i * 2 + 1], moe_signed_grid(iq3xxs_grid[q[i * 2 + 1]], mask.y));
    }
    return d * (acc.x + acc.y);
}

// Each lane reads two adjacent groups of 8. The SIMD group covers the
// 512 columns of a down projection without partitioning the row reduction.
inline float moe_iq3s_16(device const block_iq3_s & block, uint part,
                         thread const float4 * a) {
    const uint chunk = part >> 1;
    const uint scale = (block.scales[chunk >> 1] >> ((chunk & 1) * 4)) & 15;
    const float d = float(block.d) * float(2 * scale + 1);
    const uint high = uint(block.qh[chunk]) >> (4 * (part & 1));
    device const uchar * q = block.qs + 4 * part;
    float2 acc = 0;
    #pragma unroll
    for (uint i = 0; i < 2; ++i) {
        const uint signs = block.signs[part * 2 + i];
        const uint2 bits = uint2(signs & 15, signs >> 4);
        const uint2 mask = ((bits * 0x00204081u) & 0x01010101u) * 255u;
        const uint g0 = iq3s_grid[q[2 * i]     | ((high << (8 - 2 * i)) & 256)];
        const uint g1 = iq3s_grid[q[2 * i + 1] | ((high << (7 - 2 * i)) & 256)];
        acc.x += dot(a[2 * i],     moe_signed_grid(g0, mask.x));
        acc.y += dot(a[2 * i + 1], moe_signed_grid(g1, mask.y));
    }
    return d * (acc.x + acc.y);
}

inline float moe_q8_dot8(device const block_q8_0 & block, uint offset, float4 a, float4 b) {
    device const int8_t * q = block.qs + offset;
    const float4 u(q[0], q[1], q[2], q[3]);
    const float4 v(q[4], q[5], q[6], q[7]);
    return float(block.d) * (dot(a, u) + dot(b, v));
}

// Two complete gate/up pairs per SIMD group. One activation load feeds all four dots.
inline float4 moe_q8_gate_pair(device const float4 * x, device const block_q8_0 * gate,
                              device const block_q8_0 * up, uint lane) {
    float4 acc = 0;
    const uint offset = (lane & 3) * 8;
    #pragma clang loop unroll(disable)
    for (uint i = 0; i < 8; ++i) {
        const uint ib = i * 8 + (lane >> 2);
        const uint base = i * 64 + lane * 2;
        const float4 a = x[base], b = x[base + 1];
        acc.x += moe_q8_dot8(gate[ib],      offset, a, b);
        acc.y += moe_q8_dot8(up[ib],        offset, a, b);
        acc.z += moe_q8_dot8(gate[ib + 64], offset, a, b);
        acc.w += moe_q8_dot8(up[ib + 64],   offset, a, b);
    }
    return acc;
}

inline void moe_store_gate(float4 sums, device float2 * mid, uint lane) {
    const float4 gu = simd_sum(sums);
    if (lane == 0) *mid = float2(silu(gu.x) * gu.y, silu(gu.z) * gu.w);
}

inline bool moe_mask_active(uint4 mask, uint y, uint z) {
    if (y == 8) return mask.z != 0;
    const uint bit = z * 8 + y;
    const uint word = bit < 32 ? mask.x : mask.y;
    return ((word >> (bit & 31)) & 1u) != 0;
}

// Bank sizes mirror ExpertCache::limits. A retained expert packs the two
// 4096-block gate/up matrices and the down matrix in their original order.
inline device const uchar * expert_weights(uint j, device const uchar *p0,
        device const uchar *p1, device const uchar *p2, device const uchar *p3,
        device const uchar *p4){
    constexpr uint bytes=4096*(2*98+110);
    if(j<4) return p0+j*bytes;
    if(j<8) return p1+(j-4)*bytes;
    if(j<11) return p2+(j-8)*bytes;
    if(j<12) return p3;
    return p4+(j-12)*bytes;
}

inline device const uchar * expert_weights_ext(uint j,
        device const uchar *p0, device const uchar *p1, device const uchar *p2,
        device const uchar *p3, device const uchar *p4, device const uchar *p5,
        device const uchar *p6, device const uchar *p7, device const uchar *p8,
        device const uchar *p9) {
    constexpr uint bytes=4096*(2*98+110);
    if(j<16) return expert_weights(j,p0,p1,p2,p3,p4);
    if(j<32) return p5+(j-16)*bytes;
    if(j<48) return p6+(j-32)*bytes;
    if(j<64) return p7+(j-48)*bytes;
    if(j<96) return p8+(j-64)*bytes;
    return p9+(j-96)*bytes;
}

// The paged variant uses IDs 0..63 for shared scratch and 64+ for the layer.
template<bool paged>
inline void moe_gate_up_impl(
        device const float4 * x,
        device const uint * ids,
        device const block_iq3_xxs * gate,
        device const block_iq3_xxs * up,
        device const block_q8_0 * shared_gate,
        device const block_q8_0 * shared_up,
        device float2 * mid,
        device const uchar *p0,
        device const uchar *p1,
        device const uchar *p2,
        device const uchar *p3,
        device const uchar *p4,
        uint3 gid,
        ushort sg,
        ushort lane) {
    const uint pair = gid.x * 2 + sg;
    x += gid.z * 512;
    mid += (gid.z * 9 + gid.y) * 256 + pair;
    if (gid.y == 8) {
        const uint off = pair * 128;
        moe_store_gate(moe_q8_gate_pair(x, shared_gate + off, shared_up + off, lane), mid, lane);
        return;
    }
    uint expert = ids[gid.z * 8 + gid.y];
    if(paged && expert>=64){
        gate=(device const block_iq3_xxs *)expert_weights(expert-64,p0,p1,p2,p3,p4);
        up=gate+4096;
        expert=0;
    }
    const uint base = (expert * 512 + pair * 2) * 8;
    float4 acc = 0;
    #pragma clang loop unroll(disable)
    for (uint i = 0; i < 2; ++i) {
        const uint ib = base + (lane >> 3) + i * 4;
        float4 a[8];
        #pragma unroll
        for (uint j = 0; j < 8; ++j) a[j] = x[i * 256 + 8 * lane + j];
        acc.x += moe_xxs_32(gate[ib],     lane & 7, a);
        acc.y += moe_xxs_32(up[ib],       lane & 7, a);
        acc.z += moe_xxs_32(gate[ib + 8], lane & 7, a);
        acc.w += moe_xxs_32(up[ib + 8],   lane & 7, a);
    }
    moe_store_gate(acc * 0.5f, mid, lane);
}

kernel void moe_gate_up(
        device const float4 * x                [[buffer(0)]],
        device const uint * ids                [[buffer(1)]],
        device const block_iq3_xxs * gate      [[buffer(2)]],
        device const block_iq3_xxs * up        [[buffer(3)]],
        device const block_q8_0 * shared_gate  [[buffer(4)]],
        device const block_q8_0 * shared_up    [[buffer(5)]],
        device float2 * mid                    [[buffer(6)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    moe_gate_up_impl<false>(x,ids,gate,up,shared_gate,shared_up,mid,nullptr,nullptr,nullptr,nullptr,nullptr,gid,sg,lane);
}

kernel void moe_gate_up_paged(
        device const float4 * x                [[buffer(0)]],
        device const uint * ids                [[buffer(1)]],
        device const block_iq3_xxs * gate      [[buffer(2)]],
        device const block_iq3_xxs * up        [[buffer(3)]],
        device const block_q8_0 * shared_gate  [[buffer(4)]],
        device const block_q8_0 * shared_up    [[buffer(5)]],
        device float2 * mid                    [[buffer(6)]],
        device const uchar *p0 [[buffer(7)]],
        device const uchar *p1 [[buffer(8)]],
        device const uchar *p2 [[buffer(9)]],
        device const uchar *p3 [[buffer(10)]],
        device const uchar *p4 [[buffer(11)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    moe_gate_up_impl<true>(x,ids,gate,up,shared_gate,shared_up,mid,p0,p1,p2,p3,p4,gid,sg,lane);
}

kernel void moe_gate_up_v2(
        device const float4 * x                [[buffer(0)]],
        device const uint * ids                [[buffer(1)]],
        device const block_iq3_xxs * gate      [[buffer(2)]],
        device const block_iq3_xxs * up        [[buffer(3)]],
        device const block_q8_0 * shared_gate  [[buffer(4)]],
        device const block_q8_0 * shared_up    [[buffer(5)]],
        device float2 * mid                    [[buffer(6)]],
        device const uchar *p0 [[buffer(7)]],
        device const uchar *p1 [[buffer(8)]],
        device const uchar *p2 [[buffer(9)]],
        device const uchar *p3 [[buffer(10)]],
        device const uchar *p4 [[buffer(11)]],
        device const uchar *p5 [[buffer(12)]],
        device const uchar *p6 [[buffer(13)]],
        device const uchar *p7 [[buffer(14)]],
        device const uchar *p8 [[buffer(15)]],
        device const uchar *p9 [[buffer(16)]],
        constant uint4 &mask   [[buffer(17)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    if (!moe_mask_active(mask, gid.y, gid.z)) return;
    const uint pair = gid.x * 2 + sg;
    x += gid.z * 512;
    mid += (gid.z * 9 + gid.y) * 256 + pair;
    if (gid.y == 8) {
        const uint off = pair * 128;
        moe_store_gate(moe_q8_gate_pair(x, shared_gate + off, shared_up + off, lane), mid, lane);
        return;
    }
    uint expert = ids[gid.z * 8 + gid.y];
    if (expert >= 64) {
        gate = (device const block_iq3_xxs *)expert_weights_ext(expert - 64, p0,p1,p2,p3,p4,p5,p6,p7,p8,p9);
        up = gate + 4096;
        expert = 0;
    }
    const uint base = (expert * 512 + pair * 2) * 8;
    float4 acc = 0;
    #pragma clang loop unroll(disable)
    for (uint i = 0; i < 2; ++i) {
        const uint ib = base + (lane >> 3) + i * 4;
        float4 a[8];
        #pragma unroll
        for (uint j = 0; j < 8; ++j) a[j] = x[i * 256 + 8 * lane + j];
        acc.x += moe_xxs_32(gate[ib],     lane & 7, a);
        acc.y += moe_xxs_32(up[ib],       lane & 7, a);
        acc.z += moe_xxs_32(gate[ib + 8], lane & 7, a);
        acc.w += moe_xxs_32(up[ib + 8],   lane & 7, a);
    }
    moe_store_gate(acc * 0.5f, mid, lane);
}

inline float4 moe_q8_down_rows(device const float4 * mid, device const block_q8_0 * down,
                              uint lane) {
    const uint offset = (lane & 3) * 8;
    float4 acc = 0;
    #pragma unroll
    for (uint i = 0; i < 2; ++i) {
        const uint ib = i * 8 + (lane >> 2);
        const uint base = i * 64 + lane * 2;
        const float4 a = mid[base], b = mid[base + 1];
        #pragma unroll
        for (uint r = 0; r < 4; ++r) acc[r] += moe_q8_dot8(down[ib + r * 16], offset, a, b);
    }
    return acc;
}

// The paged variant uses IDs 0..63 for shared scratch and 64+ for the layer.
template<bool paged>
inline void moe_down_impl(
        device const float4 * mid,
        device const uint * ids,
        device const block_iq3_s * down,
        device const block_q8_0 * shared_down,
        device float4 * projected,
        device const uchar *p0,
        device const uchar *p1,
        device const uchar *p2,
        device const uchar *p3,
        device const uchar *p4,
        uint3 gid,
        ushort sg,
        ushort lane) {
    const uint row4 = 2 * gid.x + sg;
    const uint slot = 9 * gid.z + gid.y;
    mid += slot * 128;
    float4 acc;
    if (gid.y == 8) {
        acc = moe_q8_down_rows(mid, shared_down + row4 * 64, lane);
    } else {
        uint expert = ids[gid.z * 8 + gid.y];
        if(paged && expert>=64){
            auto ptr=expert_weights(expert-64,p0,p1,p2,p3,p4);
            down=(device const block_iq3_s *)(ptr+2*4096*98);
            expert=0;
        }
        const uint base = (expert * 512 + row4) * 8 + (lane >> 4);
        float4 a[4];
        #pragma unroll
        for (uint j = 0; j < 4; ++j) a[j] = mid[lane * 4 + j];
        #pragma unroll
        for (uint r = 0; r < 4; ++r) acc[r] = moe_iq3s_16(down[base + 2 * r], lane & 15, a);
    }
    const float4 value = simd_sum(acc);
    if (lane == 0) projected[slot * 512 + row4] = value;
}

kernel void moe_down(
        device const float4 * mid              [[buffer(0)]],
        device const uint * ids                [[buffer(1)]],
        device const block_iq3_s * down        [[buffer(2)]],
        device const block_q8_0 * shared_down  [[buffer(3)]],
        device float4 * projected              [[buffer(4)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    moe_down_impl<false>(mid,ids,down,shared_down,projected,nullptr,nullptr,nullptr,nullptr,nullptr,gid,sg,lane);
}

kernel void moe_down_paged(
        device const float4 * mid              [[buffer(0)]],
        device const uint * ids                [[buffer(1)]],
        device const block_iq3_s * down        [[buffer(2)]],
        device const block_q8_0 * shared_down  [[buffer(3)]],
        device float4 * projected              [[buffer(4)]],
        device const uchar *p0 [[buffer(5)]],
        device const uchar *p1 [[buffer(6)]],
        device const uchar *p2 [[buffer(7)]],
        device const uchar *p3 [[buffer(8)]],
        device const uchar *p4 [[buffer(9)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    moe_down_impl<true>(mid,ids,down,shared_down,projected,p0,p1,p2,p3,p4,gid,sg,lane);
}

kernel void moe_down_v2(
        device const float4 * mid              [[buffer(0)]],
        device const uint * ids                [[buffer(1)]],
        device const block_iq3_s * down        [[buffer(2)]],
        device const block_q8_0 * shared_down  [[buffer(3)]],
        device float4 * projected              [[buffer(4)]],
        device const uchar *p0 [[buffer(5)]],
        device const uchar *p1 [[buffer(6)]],
        device const uchar *p2 [[buffer(7)]],
        device const uchar *p3 [[buffer(8)]],
        device const uchar *p4 [[buffer(9)]],
        device const uchar *p5 [[buffer(10)]],
        device const uchar *p6 [[buffer(11)]],
        device const uchar *p7 [[buffer(12)]],
        device const uchar *p8 [[buffer(13)]],
        device const uchar *p9 [[buffer(14)]],
        constant uint4 &mask   [[buffer(15)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    if (!moe_mask_active(mask, gid.y, gid.z)) return;
    const uint row4 = 2 * gid.x + sg;
    const uint slot = 9 * gid.z + gid.y;
    mid += slot * 128;
    float4 acc;
    if (gid.y == 8) {
        acc = moe_q8_down_rows(mid, shared_down + row4 * 64, lane);
    } else {
        uint expert = ids[gid.z * 8 + gid.y];
        if (expert >= 64) {
            auto ptr = expert_weights_ext(expert - 64, p0,p1,p2,p3,p4,p5,p6,p7,p8,p9);
            down = (device const block_iq3_s *)(ptr + 2 * 4096 * 98);
            expert = 0;
        }
        const uint base = (expert * 512 + row4) * 8 + (lane >> 4);
        float4 a[4];
        #pragma unroll
        for (uint j = 0; j < 4; ++j) a[j] = mid[lane * 4 + j];
        #pragma unroll
        for (uint r = 0; r < 4; ++r) acc[r] = moe_iq3s_16(down[base + 2 * r], lane & 15, a);
    }
    const float4 value = simd_sum(acc);
    if (lane == 0) projected[slot * 512 + row4] = value;
}

kernel void moe_sum(
        device const float4 * projected [[buffer(0)]],
        device const float * weights    [[buffer(1)]],
        device float4 * out             [[buffer(2)]],
        uint3 gid [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]]) {
    const uint col = gid.x * 128 + tid;
    projected += gid.y * 9 * 512 + col;
    weights += gid.y * 9;
    float4 acc = 0;
    #pragma unroll
    for (uint i = 0; i < 9; ++i) acc += projected[i * 512] * weights[i];
    out[gid.y * 512 + col] = acc;
}

// Each Q8 matrix occupies 32768 blocks. The output rank stays fixed,
// even if the weights live at a different position in the scratch buffer.
inline void mtp_gate_up_impl(device const float4 *x, device const block_q8_0 *gate,
                          device const block_q8_0 *up, device const block_q8_0 *shared_gate,
                          device const block_q8_0 *shared_up, device float2 *mid,
                          uint3 gid, ushort sg, ushort lane, uint slot) {
    const uint pair=gid.x*2+sg;
    const uint off=pair*128;
    if(gid.y==8){
        gate=shared_gate;
        up=shared_up;
    } else {
        gate+=slot*32768;
        up+=slot*32768;
    }
    moe_store_gate(moe_q8_gate_pair(x,gate+off,up+off,lane),mid+gid.y*256+pair,lane);
}

inline void mtp_down_impl(device const float4 *mid, device const block_q8_0 *down,
                          device const block_q8_0 *shared_down, device float4 *projected,
                          uint3 gid, ushort sg, ushort lane, uint slot) {
    const uint row4=gid.x*2+sg;
    if(gid.y==8) down=shared_down;
    else down+=slot*32768;
    const float4 value=simd_sum(moe_q8_down_rows(mid+gid.y*128,down+row4*64,lane));
    if(lane==0) projected[gid.y*512+row4]=value;
}

kernel void mtp_gate_up_cached(
        device const float4 * x               [[buffer(0)]],
        device const block_q8_0 * gate        [[buffer(1)]],
        device const block_q8_0 * up          [[buffer(2)]],
        device const block_q8_0 * shared_gate [[buffer(3)]],
        device const block_q8_0 * shared_up   [[buffer(4)]],
        device float2 * mid                   [[buffer(5)]],
        device const uint * slots             [[buffer(6)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    mtp_gate_up_impl(x,gate,up,shared_gate,shared_up,mid,gid,sg,lane,gid.y==8?0:slots[gid.y]);
}

kernel void mtp_down_cached(
        device const float4 * mid             [[buffer(0)]],
        device const block_q8_0 * down        [[buffer(1)]],
        device const block_q8_0 * shared_down [[buffer(2)]],
        device float4 * projected             [[buffer(3)]],
        device const uint * slots             [[buffer(4)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    mtp_down_impl(mid,down,shared_down,projected,gid,sg,lane,gid.y==8?0:slots[gid.y]);
}

kernel void mtp_gate_up_masked(
        device const float4 * x               [[buffer(0)]],
        device const block_q8_0 * gate        [[buffer(1)]],
        device const block_q8_0 * up          [[buffer(2)]],
        device const block_q8_0 * shared_gate [[buffer(3)]],
        device const block_q8_0 * shared_up   [[buffer(4)]],
        device float2 * mid                   [[buffer(5)]],
        device const uint * slots             [[buffer(6)]],
        constant uint4 &mask                  [[buffer(7)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    if (!moe_mask_active(mask, gid.y, 0)) return;
    mtp_gate_up_impl(x,gate,up,shared_gate,shared_up,mid,gid,sg,lane,gid.y==8?0:slots[gid.y]);
}

kernel void mtp_down_masked(
        device const float4 * mid             [[buffer(0)]],
        device const block_q8_0 * down        [[buffer(1)]],
        device const block_q8_0 * shared_down [[buffer(2)]],
        device float4 * projected             [[buffer(3)]],
        device const uint * slots             [[buffer(4)]],
        constant uint4 &mask                  [[buffer(5)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    if (!moe_mask_active(mask, gid.y, 0)) return;
    mtp_down_impl(mid,down,shared_down,projected,gid,sg,lane,gid.y==8?0:slots[gid.y]);
}

// Batched shared-expert projections read each Q8_0 weight block once across
// all B tokens in the batch (saving (B-1) * 133.6 MB across 40 layers).
// Compile-time B keeps all accumulators in registers with zero stack spills.
template<int B>
inline void moe_shared_gate_up_impl(
        device const float4 * x,
        device const block_q8_0 * shared_gate,
        device const block_q8_0 * shared_up,
        device float2 * mid,
        uint gid, ushort sg, ushort lane) {
    const uint pair = gid * 2 + sg;
    const uint off = pair * 128;
    const uint offset = (lane & 3) * 8;
    float4 acc[B];
    #pragma unroll
    for (int t = 0; t < B; ++t) acc[t] = 0;
    #pragma clang loop unroll(disable)
    for (uint i = 0; i < 8; ++i) {
        const uint ib = i * 8 + (lane >> 2);
        const uint base = i * 64 + lane * 2;
        device const block_q8_0 &g0 = shared_gate[off + ib];
        device const block_q8_0 &u0 = shared_up[off + ib];
        device const block_q8_0 &g1 = shared_gate[off + ib + 64];
        device const block_q8_0 &u1 = shared_up[off + ib + 64];
        const float dg0 = float(g0.d), du0 = float(u0.d), dg1 = float(g1.d), du1 = float(u1.d);
        device const packed_char4 *qg0 = (device const packed_char4 *)(g0.qs + offset);
        device const packed_char4 *qu0 = (device const packed_char4 *)(u0.qs + offset);
        device const packed_char4 *qg1 = (device const packed_char4 *)(g1.qs + offset);
        device const packed_char4 *qu1 = (device const packed_char4 *)(u1.qs + offset);
        const float4 g0a = float4(char4(qg0[0])), g0b = float4(char4(qg0[1]));
        const float4 u0a = float4(char4(qu0[0])), u0b = float4(char4(qu0[1]));
        const float4 g1a = float4(char4(qg1[0])), g1b = float4(char4(qg1[1]));
        const float4 u1a = float4(char4(qu1[0])), u1b = float4(char4(qu1[1]));
        #pragma unroll
        for (int t = 0; t < B; ++t) {
            const float4 a = x[t * 512 + base], b = x[t * 512 + base + 1];
            acc[t].x += dg0 * (dot(a, g0a) + dot(b, g0b));
            acc[t].y += du0 * (dot(a, u0a) + dot(b, u0b));
            acc[t].z += dg1 * (dot(a, g1a) + dot(b, g1b));
            acc[t].w += du1 * (dot(a, u1a) + dot(b, u1b));
        }
    }
    #pragma unroll
    for (int t = 0; t < B; ++t)
        moe_store_gate(acc[t], mid + (t * 9 + 8) * 256 + pair, lane);
}

template<int B>
inline void moe_shared_down_impl(
        device const float4 * mid,
        device const block_q8_0 * shared_down,
        device float4 * projected,
        uint gid, ushort sg, ushort lane) {
    const uint row4 = 2 * gid + sg;
    const uint offset = (lane & 3) * 8;
    device const block_q8_0 *down = shared_down + row4 * 64;
    float4 acc[B];
    #pragma unroll
    for (int t = 0; t < B; ++t) acc[t] = 0;
    #pragma unroll
    for (uint i = 0; i < 2; ++i) {
        const uint ib = i * 8 + (lane >> 2);
        const uint base = i * 64 + lane * 2;
        #pragma unroll
        for (uint r = 0; r < 4; ++r) {
            device const block_q8_0 &blk = down[ib + r * 16];
            const float d = float(blk.d);
            device const packed_char4 *q = (device const packed_char4 *)(blk.qs + offset);
            const float4 u = float4(char4(q[0])), v = float4(char4(q[1]));
            #pragma unroll
            for (int t = 0; t < B; ++t) {
                device const float4 *mt = mid + (t * 9 + 8) * 128;
                acc[t][r] += d * (dot(mt[base], u) + dot(mt[base + 1], v));
            }
        }
    }
    #pragma unroll
    for (int t = 0; t < B; ++t) {
        const float4 val = simd_sum(acc[t]);
        if (lane == 0) projected[(t * 9 + 8) * 512 + row4] = val;
    }
}

#define SHARED_BATCH(B) \
kernel void moe_shared_gate_up_##B(device const float4 *x [[buffer(0)]], \
    device const block_q8_0 *sgw [[buffer(1)]], device const block_q8_0 *suw [[buffer(2)]], \
    device float2 *mid [[buffer(3)]], uint gid [[threadgroup_position_in_grid]], \
    ushort sg [[simdgroup_index_in_threadgroup]], ushort lane [[thread_index_in_simdgroup]]) { \
    moe_shared_gate_up_impl<B>(x, sgw, suw, mid, gid, sg, lane); } \
kernel void moe_shared_down_##B(device const float4 *mid [[buffer(0)]], \
    device const block_q8_0 *sdw [[buffer(1)]], device float4 *proj [[buffer(2)]], \
    uint gid [[threadgroup_position_in_grid]], ushort sg [[simdgroup_index_in_threadgroup]], \
    ushort lane [[thread_index_in_simdgroup]]) { \
    moe_shared_down_impl<B>(mid, sdw, proj, gid, sg, lane); }

SHARED_BATCH(1) SHARED_BATCH(2) SHARED_BATCH(3) SHARED_BATCH(4)
SHARED_BATCH(5) SHARED_BATCH(6) SHARED_BATCH(7) SHARED_BATCH(8)

// Expert-sorted prefill pair: all (token, rank) entries for the same expert
// are contiguous in items[] so concurrent threadgroups share weights in L2
// while keeping zero register spills and bit-identical arithmetic.
struct MoEGroupItem {
    uint expert;
    uint token;
    uint slot;
};

inline void moe_group_gate_up_iq3_core(
        device const float4 * x,
        device const MoEGroupItem & item,
        device const block_iq3_xxs * gate,
        device const block_iq3_xxs * up,
        device float2 * mid,
        uint pair, ushort lane) {
    x += item.token * 512;
    mid += item.slot * 256 + pair;
    const uint base = pair * 16;
    float4 acc = 0;
    #pragma clang loop unroll(disable)
    for (uint i = 0; i < 2; ++i) {
        const uint ib = base + (lane >> 3) + i * 4;
        float4 a[8];
        #pragma unroll
        for (uint j = 0; j < 8; ++j) a[j] = x[i * 256 + 8 * lane + j];
        acc.x += moe_xxs_32(gate[ib],     lane & 7, a);
        acc.y += moe_xxs_32(up[ib],       lane & 7, a);
        acc.z += moe_xxs_32(gate[ib + 8], lane & 7, a);
        acc.w += moe_xxs_32(up[ib + 8],   lane & 7, a);
    }
    moe_store_gate(acc * 0.5f, mid, lane);
}

kernel void moe_group_gate_up(
        device const float4 * x               [[buffer(0)]],
        device const MoEGroupItem * items     [[buffer(1)]],
        device const block_iq3_xxs * gate     [[buffer(2)]],
        device const block_iq3_xxs * up       [[buffer(3)]],
        device float2 * mid                   [[buffer(4)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    device const MoEGroupItem & item = items[gid.y];
    const uint expert = item.expert;
    moe_group_gate_up_iq3_core(x, item, gate + expert * 4096, up + expert * 4096, mid, gid.x * 2 + sg, lane);
}

kernel void moe_group_gate_up_v2(
        device const float4 * x               [[buffer(0)]],
        device const MoEGroupItem * items     [[buffer(1)]],
        device const block_iq3_xxs * gate     [[buffer(2)]],
        device const block_iq3_xxs * up       [[buffer(3)]],
        device float2 * mid                   [[buffer(4)]],
        device const uchar *p0 [[buffer(5)]],  device const uchar *p1 [[buffer(6)]],
        device const uchar *p2 [[buffer(7)]],  device const uchar *p3 [[buffer(8)]],
        device const uchar *p4 [[buffer(9)]],  device const uchar *p5 [[buffer(10)]],
        device const uchar *p6 [[buffer(11)]], device const uchar *p7 [[buffer(12)]],
        device const uchar *p8 [[buffer(13)]], device const uchar *p9 [[buffer(14)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    device const MoEGroupItem & item = items[gid.y];
    const uint expert = item.expert;
    if (expert >= 64) {
        gate = (device const block_iq3_xxs *)expert_weights_ext(expert - 64, p0,p1,p2,p3,p4,p5,p6,p7,p8,p9);
        up = gate + 4096;
    } else {
        gate += expert * 4096;
        up += expert * 4096;
    }
    moe_group_gate_up_iq3_core(x, item, gate, up, mid, gid.x * 2 + sg, lane);
}

inline void moe_group_down_iq3_core(
        device const float4 * mid,
        device const MoEGroupItem & item,
        device const block_iq3_s * down,
        device float4 * projected,
        uint row4, ushort lane) {
    mid += item.slot * 128;
    const uint base = row4 * 8 + (lane >> 4);
    float4 a[4], acc;
    #pragma unroll
    for (uint j = 0; j < 4; ++j) a[j] = mid[lane * 4 + j];
    #pragma unroll
    for (uint r = 0; r < 4; ++r) acc[r] = moe_iq3s_16(down[base + 2 * r], lane & 15, a);
    const float4 value = simd_sum(acc);
    if (lane == 0) projected[item.slot * 512 + row4] = value;
}

kernel void moe_group_down(
        device const float4 * mid             [[buffer(0)]],
        device const MoEGroupItem * items     [[buffer(1)]],
        device const block_iq3_s * down       [[buffer(2)]],
        device float4 * projected             [[buffer(3)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    device const MoEGroupItem & item = items[gid.y];
    moe_group_down_iq3_core(mid, item, down + item.expert * 4096, projected, 2 * gid.x + sg, lane);
}

kernel void moe_group_down_v2(
        device const float4 * mid             [[buffer(0)]],
        device const MoEGroupItem * items     [[buffer(1)]],
        device const block_iq3_s * down       [[buffer(2)]],
        device float4 * projected             [[buffer(3)]],
        device const uchar *p0 [[buffer(4)]],  device const uchar *p1 [[buffer(5)]],
        device const uchar *p2 [[buffer(6)]],  device const uchar *p3 [[buffer(7)]],
        device const uchar *p4 [[buffer(8)]],  device const uchar *p5 [[buffer(9)]],
        device const uchar *p6 [[buffer(10)]], device const uchar *p7 [[buffer(11)]],
        device const uchar *p8 [[buffer(12)]], device const uchar *p9 [[buffer(13)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    device const MoEGroupItem & item = items[gid.y];
    const uint expert = item.expert;
    if (expert >= 64) {
        auto ptr = expert_weights_ext(expert - 64, p0,p1,p2,p3,p4,p5,p6,p7,p8,p9);
        down = (device const block_iq3_s *)(ptr + 2 * 4096 * 98);
    } else {
        down += expert * 4096;
    }
    moe_group_down_iq3_core(mid, item, down, projected, 2 * gid.x + sg, lane);
}

// Batched router SGEMM for prefill (32 rows x 32 tokens, 9 x ceil(N/32) groups of 128 threads).
kernel void moe_router_sgemm(
        device const float *x           [[buffer(0)]],
        device const float *router      [[buffer(1)]],
        device const float *shared_gate [[buffer(2)]],
        device float *logits            [[buffer(3)]],
        constant uint2 &meta            [[buffer(4)]],
        uint2 tgid [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
    const uint n = meta.x;
    const uint row0 = tgid.x * 32;
    const uint tok0 = tgid.y * 32;
    if (row0 > 256 || tok0 >= n) return;

    threadgroup float shW[32 * 36];
    threadgroup float shX[32 * 36];
    const uint sg_r = (sg >> 1) * 16;
    const uint sg_c = (sg & 1) * 16;
    simdgroup_float8x8 acc[2][2];
    #pragma unroll
    for (int i = 0; i < 2; ++i)
        #pragma unroll
        for (int j = 0; j < 2; ++j)
            acc[i][j] = make_filled_simdgroup_matrix<float, 8, 8>(0.f);

    const uint wr = tid >> 2;
    const uint wk = (tid & 3) * 8;
    const uint xt = tid >> 2;
    const uint xk = (tid & 3) * 8;
    const uint gr = row0 + wr;
    const uint gTok = tok0 + xt;

    for (uint kb = 0; kb < 64; ++kb) {
        if (gr <= 256) {
            device const float4 *wp = (device const float4 *)((gr == 256 ? shared_gate : router + gr * 2048) + kb * 32 + wk);
            const float4 a = wp[0], b = wp[1];
            shW[wr * 36 + wk + 0] = a.x; shW[wr * 36 + wk + 1] = a.y;
            shW[wr * 36 + wk + 2] = a.z; shW[wr * 36 + wk + 3] = a.w;
            shW[wr * 36 + wk + 4] = b.x; shW[wr * 36 + wk + 5] = b.y;
            shW[wr * 36 + wk + 6] = b.z; shW[wr * 36 + wk + 7] = b.w;
        } else {
            #pragma unroll
            for (uint u = 0; u < 8; ++u) shW[wr * 36 + wk + u] = 0.f;
        }
        if (gTok < n) {
            device const float4 *xp = (device const float4 *)(x + gTok * 2048 + kb * 32 + xk);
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
            simdgroup_float8x8 a0, a1, b0, b1;
            simdgroup_load(a0, shW + (sg_r + 0) * 36 + k, 36);
            simdgroup_load(a1, shW + (sg_r + 8) * 36 + k, 36);
            simdgroup_load(b0, shX + k * 36 + (sg_c + 0), 36);
            simdgroup_load(b1, shX + k * 36 + (sg_c + 8), 36);
            simdgroup_multiply_accumulate(acc[0][0], a0, b0, acc[0][0]);
            simdgroup_multiply_accumulate(acc[0][1], a0, b1, acc[0][1]);
            simdgroup_multiply_accumulate(acc[1][0], a1, b0, acc[1][0]);
            simdgroup_multiply_accumulate(acc[1][1], a1, b1, acc[1][1]);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    simdgroup_store(acc[0][0], shW + (sg_r + 0) * 36 + (sg_c + 0), 36);
    simdgroup_store(acc[0][1], shW + (sg_r + 0) * 36 + (sg_c + 8), 36);
    simdgroup_store(acc[1][0], shW + (sg_r + 8) * 36 + (sg_c + 0), 36);
    simdgroup_store(acc[1][1], shW + (sg_r + 8) * 36 + (sg_c + 8), 36);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (gTok < n) {
        #pragma unroll
        for (uint u = 0; u < 8; ++u) {
            const uint r = wk + u;
            if (row0 + r <= 256) logits[gTok * 257 + (row0 + r)] = shW[r * 36 + xt];
        }
    }
}

// Batched Q8_0 shared-expert SGEMM for prefill (32 rows x 32 tokens gate_up, 64 rows x 32 tokens down).
kernel void moe_shared_gate_up_sgemm(
        device const float *x                  [[buffer(0)]],
        device const block_q8_0 *shared_gate   [[buffer(1)]],
        device const block_q8_0 *shared_up     [[buffer(2)]],
        device float *mid                      [[buffer(3)]],
        constant uint2 &meta                   [[buffer(4)]],
        uint2 tgid [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
    const uint n = meta.x;
    const uint row0 = tgid.x * 32;
    const uint tok0 = tgid.y * 32;
    if (row0 >= 512 || tok0 >= n) return;

    threadgroup float shW[32 * 36];
    threadgroup float shX[32 * 36];
    const uint sg_r = (sg >> 1) * 16;
    const uint sg_c = (sg & 1) * 16;
    simdgroup_float8x8 accG[2][2], accU[2][2];
    #pragma unroll
    for (int i = 0; i < 2; ++i)
        #pragma unroll
        for (int j = 0; j < 2; ++j) {
            accG[i][j] = make_filled_simdgroup_matrix<float, 8, 8>(0.f);
            accU[i][j] = make_filled_simdgroup_matrix<float, 8, 8>(0.f);
        }

    const uint wr = tid >> 2;
    const uint wk = (tid & 3) * 8;
    const uint xt = tid >> 2;
    const uint xk = (tid & 3) * 8;
    const uint gTok = tok0 + xt;

    for (uint kb = 0; kb < 64; ++kb) {
        if (gTok < n) {
            device const float4 *xp = (device const float4 *)(x + gTok * 2048 + kb * 32 + xk);
            const float4 a = xp[0], b = xp[1];
            shX[(xk + 0) * 36 + xt] = a.x; shX[(xk + 1) * 36 + xt] = a.y;
            shX[(xk + 2) * 36 + xt] = a.z; shX[(xk + 3) * 36 + xt] = a.w;
            shX[(xk + 4) * 36 + xt] = b.x; shX[(xk + 5) * 36 + xt] = b.y;
            shX[(xk + 6) * 36 + xt] = b.z; shX[(xk + 7) * 36 + xt] = b.w;
        } else {
            #pragma unroll
            for (uint u = 0; u < 8; ++u) shX[(xk + u) * 36 + xt] = 0.f;
        }
        {
            device const block_q8_0 &blk = shared_gate[(row0 + wr) * 64 + kb];
            const float d = float(blk.d);
            device const packed_char4 *q = (device const packed_char4 *)(blk.qs + wk);
            const float4 a = float4(char4(q[0])) * d, b = float4(char4(q[1])) * d;
            shW[wr * 36 + wk + 0] = a.x; shW[wr * 36 + wk + 1] = a.y;
            shW[wr * 36 + wk + 2] = a.z; shW[wr * 36 + wk + 3] = a.w;
            shW[wr * 36 + wk + 4] = b.x; shW[wr * 36 + wk + 5] = b.y;
            shW[wr * 36 + wk + 6] = b.z; shW[wr * 36 + wk + 7] = b.w;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        #pragma unroll
        for (uint k = 0; k < 32; k += 8) {
            simdgroup_float8x8 a0, a1, b0, b1;
            simdgroup_load(a0, shW + (sg_r + 0) * 36 + k, 36);
            simdgroup_load(a1, shW + (sg_r + 8) * 36 + k, 36);
            simdgroup_load(b0, shX + k * 36 + (sg_c + 0), 36);
            simdgroup_load(b1, shX + k * 36 + (sg_c + 8), 36);
            simdgroup_multiply_accumulate(accG[0][0], a0, b0, accG[0][0]);
            simdgroup_multiply_accumulate(accG[0][1], a0, b1, accG[0][1]);
            simdgroup_multiply_accumulate(accG[1][0], a1, b0, accG[1][0]);
            simdgroup_multiply_accumulate(accG[1][1], a1, b1, accG[1][1]);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        {
            device const block_q8_0 &blk = shared_up[(row0 + wr) * 64 + kb];
            const float d = float(blk.d);
            device const packed_char4 *q = (device const packed_char4 *)(blk.qs + wk);
            const float4 a = float4(char4(q[0])) * d, b = float4(char4(q[1])) * d;
            shW[wr * 36 + wk + 0] = a.x; shW[wr * 36 + wk + 1] = a.y;
            shW[wr * 36 + wk + 2] = a.z; shW[wr * 36 + wk + 3] = a.w;
            shW[wr * 36 + wk + 4] = b.x; shW[wr * 36 + wk + 5] = b.y;
            shW[wr * 36 + wk + 6] = b.z; shW[wr * 36 + wk + 7] = b.w;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        #pragma unroll
        for (uint k = 0; k < 32; k += 8) {
            simdgroup_float8x8 a0, a1, b0, b1;
            simdgroup_load(a0, shW + (sg_r + 0) * 36 + k, 36);
            simdgroup_load(a1, shW + (sg_r + 8) * 36 + k, 36);
            simdgroup_load(b0, shX + k * 36 + (sg_c + 0), 36);
            simdgroup_load(b1, shX + k * 36 + (sg_c + 8), 36);
            simdgroup_multiply_accumulate(accU[0][0], a0, b0, accU[0][0]);
            simdgroup_multiply_accumulate(accU[0][1], a0, b1, accU[0][1]);
            simdgroup_multiply_accumulate(accU[1][0], a1, b0, accU[1][0]);
            simdgroup_multiply_accumulate(accU[1][1], a1, b1, accU[1][1]);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    simdgroup_store(accG[0][0], shW + (sg_r + 0) * 36 + (sg_c + 0), 36);
    simdgroup_store(accG[0][1], shW + (sg_r + 0) * 36 + (sg_c + 8), 36);
    simdgroup_store(accG[1][0], shW + (sg_r + 8) * 36 + (sg_c + 0), 36);
    simdgroup_store(accG[1][1], shW + (sg_r + 8) * 36 + (sg_c + 8), 36);
    simdgroup_store(accU[0][0], shX + (sg_r + 0) * 36 + (sg_c + 0), 36);
    simdgroup_store(accU[0][1], shX + (sg_r + 0) * 36 + (sg_c + 8), 36);
    simdgroup_store(accU[1][0], shX + (sg_r + 8) * 36 + (sg_c + 0), 36);
    simdgroup_store(accU[1][1], shX + (sg_r + 8) * 36 + (sg_c + 8), 36);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (gTok < n) {
        const uint dstBase = (gTok * 9 + 8) * 512 + row0 + xk;
        #pragma unroll
        for (uint u = 0; u < 8; ++u)
            mid[dstBase + u] = silu(shW[(xk + u) * 36 + xt]) * shX[(xk + u) * 36 + xt];
    }
}

kernel void moe_shared_down_sgemm(
        device const float *mid                [[buffer(0)]],
        device const block_q8_0 *shared_down   [[buffer(1)]],
        device float *projected                [[buffer(2)]],
        constant uint2 &meta                   [[buffer(3)]],
        uint2 tgid [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
    const uint n = meta.x;
    const uint row0 = tgid.x * 64;
    const uint tok0 = tgid.y * 32;
    if (row0 >= 2048 || tok0 >= n) return;

    threadgroup float shW[64 * 36];
    threadgroup float shX[32 * 36];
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

    for (uint kb = 0; kb < 16; ++kb) {
        #pragma unroll
        for (uint halfR = 0; halfR < 2; ++halfR) {
            const uint lr = wr + halfR * 32;
            device const block_q8_0 &blk = shared_down[(row0 + lr) * 16 + kb];
            const float d = float(blk.d);
            device const packed_char4 *q = (device const packed_char4 *)(blk.qs + wk);
            const float4 a = float4(char4(q[0])) * d, b = float4(char4(q[1])) * d;
            shW[lr * 36 + wk + 0] = a.x; shW[lr * 36 + wk + 1] = a.y;
            shW[lr * 36 + wk + 2] = a.z; shW[lr * 36 + wk + 3] = a.w;
            shW[lr * 36 + wk + 4] = b.x; shW[lr * 36 + wk + 5] = b.y;
            shW[lr * 36 + wk + 6] = b.z; shW[lr * 36 + wk + 7] = b.w;
        }
        if (gTok < n) {
            device const float4 *xp = (device const float4 *)(mid + (gTok * 9 + 8) * 512 + kb * 32 + xk);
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
        const uint dstBase = (gTok * 9 + 8) * 2048 + row0;
        #pragma unroll
        for (uint halfR = 0; halfR < 2; ++halfR) {
            const uint rBase = halfR * 32 + wk;
            #pragma unroll
            for (uint u = 0; u < 8; ++u) projected[dstBase + rBase + u] = shW[(rBase + u) * 36 + xt];
        }
    }
}

// Multi-token grouped MoE SGEMM spans (up to 32 tokens per expert per span).
struct MoEGroupSpan {
    uint expert;
    uint offset;
    uint count;
    uint pad;
};
struct MoETokenSlot {
    uint token;
    uint slot;
};

inline void iq3xxs_dequant8(device const block_iq3_xxs &block, uint chunk, uint off8, thread float *dst) {
    const uint i = off8 >> 3;
    device const uchar *q = block.qs + 8 * chunk;
    device const ushort *sc = (device const ushort *)(block.qs + 64 + 4 * chunk);
    const uint meta = uint(sc[0]) | (uint(sc[1]) << 16);
    const float d = float(block.d) * (0.5f + float(meta >> 28)) * 0.5f;
    const uint2 mask = as_type<uint2>(ksigns64[(meta >> (7 * i)) & 127]);
    const float4 v0 = moe_signed_grid(iq3xxs_grid[q[i * 2]],     mask.x) * d;
    const float4 v1 = moe_signed_grid(iq3xxs_grid[q[i * 2 + 1]], mask.y) * d;
    dst[0] = v0.x; dst[1] = v0.y; dst[2] = v0.z; dst[3] = v0.w;
    dst[4] = v1.x; dst[5] = v1.y; dst[6] = v1.z; dst[7] = v1.w;
}

inline void iq3s_dequant8(device const block_iq3_s &block, uint chunk, uint off8, thread float *dst) {
    const uint g8 = off8 >> 3;
    const uint part = chunk * 2 + (g8 >> 1);
    const uint i = g8 & 1;
    const uint scale = (block.scales[chunk >> 1] >> ((chunk & 1) * 4)) & 15;
    const float d = float(block.d) * float(2 * scale + 1);
    const uint high = uint(block.qh[chunk]) >> (4 * (part & 1));
    device const uchar *q = block.qs + 4 * part;
    const uint signs = block.signs[part * 2 + i];
    const uint2 bits = uint2(signs & 15, signs >> 4);
    const uint2 mask = ((bits * 0x00204081u) & 0x01010101u) * 255u;
    const uint g0 = iq3s_grid[q[2 * i]     | ((high << (8 - 2 * i)) & 256)];
    const uint g1 = iq3s_grid[q[2 * i + 1] | ((high << (7 - 2 * i)) & 256)];
    const float4 v0 = moe_signed_grid(g0, mask.x) * d;
    const float4 v1 = moe_signed_grid(g1, mask.y) * d;
    dst[0] = v0.x; dst[1] = v0.y; dst[2] = v0.z; dst[3] = v0.w;
    dst[4] = v1.x; dst[5] = v1.y; dst[6] = v1.z; dst[7] = v1.w;
}

inline void moe_span_gate_up_iq3_core(
        device const float *x, device const MoEGroupSpan &sp, device const MoETokenSlot *pairs,
        device const block_iq3_xxs *gate, device const block_iq3_xxs *up, device float *mid,
        uint2 tgid, uint tid, ushort sg,
        threadgroup float *shW, threadgroup float *shX,
        threadgroup uint *shTok, threadgroup uint *shSlot) {
    const uint row0 = tgid.x * 32;
    if (tid < 32) {
        if (tid < sp.count) { shTok[tid] = pairs[sp.offset + tid].token; shSlot[tid] = pairs[sp.offset + tid].slot; }
        else { shTok[tid] = 0; shSlot[tid] = 0; }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    const uint sg_r = (sg >> 1) * 16;
    const uint sg_c = (sg & 1) * 16;
    simdgroup_float8x8 accG[2][2], accU[2][2];
    #pragma unroll
    for (int i = 0; i < 2; ++i)
        #pragma unroll
        for (int j = 0; j < 2; ++j) {
            accG[i][j] = make_filled_simdgroup_matrix<float, 8, 8>(0.f);
            accU[i][j] = make_filled_simdgroup_matrix<float, 8, 8>(0.f);
        }

    const uint wr = tid >> 2, wk = (tid & 3) * 8;
    const uint xt = tid >> 2, xk = (tid & 3) * 8;
    const bool validTok = xt < sp.count;
    const uint tokIdx = shTok[xt];

    for (uint ks = 0; ks < 64; ++ks) {
        const uint qb = ks >> 3, ch = ks & 7;
        if (validTok) {
            device const float4 *xp = (device const float4 *)(x + tokIdx * 2048 + ks * 32 + xk);
            const float4 a = xp[0], b = xp[1];
            shX[(xk + 0) * 36 + xt] = a.x; shX[(xk + 1) * 36 + xt] = a.y;
            shX[(xk + 2) * 36 + xt] = a.z; shX[(xk + 3) * 36 + xt] = a.w;
            shX[(xk + 4) * 36 + xt] = b.x; shX[(xk + 5) * 36 + xt] = b.y;
            shX[(xk + 6) * 36 + xt] = b.z; shX[(xk + 7) * 36 + xt] = b.w;
        } else {
            #pragma unroll
            for (uint u = 0; u < 8; ++u) shX[(xk + u) * 36 + xt] = 0.f;
        }
        float tmp[8];
        iq3xxs_dequant8(gate[(row0 + wr) * 8 + qb], ch, wk, tmp);
        #pragma unroll
        for (uint u = 0; u < 8; ++u) shW[wr * 36 + wk + u] = tmp[u];
        threadgroup_barrier(mem_flags::mem_threadgroup);
        #pragma unroll
        for (uint k = 0; k < 32; k += 8) {
            simdgroup_float8x8 a0, a1, b0, b1;
            simdgroup_load(a0, shW + (sg_r + 0) * 36 + k, 36);
            simdgroup_load(a1, shW + (sg_r + 8) * 36 + k, 36);
            simdgroup_load(b0, shX + k * 36 + (sg_c + 0), 36);
            simdgroup_load(b1, shX + k * 36 + (sg_c + 8), 36);
            simdgroup_multiply_accumulate(accG[0][0], a0, b0, accG[0][0]);
            simdgroup_multiply_accumulate(accG[0][1], a0, b1, accG[0][1]);
            simdgroup_multiply_accumulate(accG[1][0], a1, b0, accG[1][0]);
            simdgroup_multiply_accumulate(accG[1][1], a1, b1, accG[1][1]);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        iq3xxs_dequant8(up[(row0 + wr) * 8 + qb], ch, wk, tmp);
        #pragma unroll
        for (uint u = 0; u < 8; ++u) shW[wr * 36 + wk + u] = tmp[u];
        threadgroup_barrier(mem_flags::mem_threadgroup);
        #pragma unroll
        for (uint k = 0; k < 32; k += 8) {
            simdgroup_float8x8 a0, a1, b0, b1;
            simdgroup_load(a0, shW + (sg_r + 0) * 36 + k, 36);
            simdgroup_load(a1, shW + (sg_r + 8) * 36 + k, 36);
            simdgroup_load(b0, shX + k * 36 + (sg_c + 0), 36);
            simdgroup_load(b1, shX + k * 36 + (sg_c + 8), 36);
            simdgroup_multiply_accumulate(accU[0][0], a0, b0, accU[0][0]);
            simdgroup_multiply_accumulate(accU[0][1], a0, b1, accU[0][1]);
            simdgroup_multiply_accumulate(accU[1][0], a1, b0, accU[1][0]);
            simdgroup_multiply_accumulate(accU[1][1], a1, b1, accU[1][1]);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    simdgroup_store(accG[0][0], shW + (sg_r + 0) * 36 + (sg_c + 0), 36);
    simdgroup_store(accG[0][1], shW + (sg_r + 0) * 36 + (sg_c + 8), 36);
    simdgroup_store(accG[1][0], shW + (sg_r + 8) * 36 + (sg_c + 0), 36);
    simdgroup_store(accG[1][1], shW + (sg_r + 8) * 36 + (sg_c + 8), 36);
    simdgroup_store(accU[0][0], shX + (sg_r + 0) * 36 + (sg_c + 0), 36);
    simdgroup_store(accU[0][1], shX + (sg_r + 0) * 36 + (sg_c + 8), 36);
    simdgroup_store(accU[1][0], shX + (sg_r + 8) * 36 + (sg_c + 0), 36);
    simdgroup_store(accU[1][1], shX + (sg_r + 8) * 36 + (sg_c + 8), 36);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (validTok) {
        const uint dstBase = shSlot[xt] * 512 + row0 + xk;
        #pragma unroll
        for (uint u = 0; u < 8; ++u)
            mid[dstBase + u] = silu(shW[(xk + u) * 36 + xt]) * shX[(xk + u) * 36 + xt];
    }
}

kernel void moe_span_gate_up(
        device const float *x                [[buffer(0)]],
        device const MoEGroupSpan *spans     [[buffer(1)]],
        device const MoETokenSlot *pairs     [[buffer(2)]],
        device const block_iq3_xxs *gate     [[buffer(3)]],
        device const block_iq3_xxs *up       [[buffer(4)]],
        device float *mid                    [[buffer(5)]],
        uint2 tgid [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
    threadgroup float shW[32 * 36], shX[32 * 36];
    threadgroup uint shTok[32], shSlot[32];
    device const MoEGroupSpan &sp = spans[tgid.y];
    const uint expert = sp.expert;
    moe_span_gate_up_iq3_core(x, sp, pairs, gate + expert * 4096, up + expert * 4096, mid, tgid, tid, sg, shW, shX, shTok, shSlot);
}

kernel void moe_span_gate_up_v2(
        device const float *x                [[buffer(0)]],
        device const MoEGroupSpan *spans     [[buffer(1)]],
        device const MoETokenSlot *pairs     [[buffer(2)]],
        device const block_iq3_xxs *gate     [[buffer(3)]],
        device const block_iq3_xxs *up       [[buffer(4)]],
        device float *mid                    [[buffer(5)]],
        device const uchar *p0 [[buffer(6)]],  device const uchar *p1 [[buffer(7)]],
        device const uchar *p2 [[buffer(8)]],  device const uchar *p3 [[buffer(9)]],
        device const uchar *p4 [[buffer(10)]], device const uchar *p5 [[buffer(11)]],
        device const uchar *p6 [[buffer(12)]], device const uchar *p7 [[buffer(13)]],
        device const uchar *p8 [[buffer(14)]], device const uchar *p9 [[buffer(15)]],
        uint2 tgid [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
    threadgroup float shW[32 * 36], shX[32 * 36];
    threadgroup uint shTok[32], shSlot[32];
    device const MoEGroupSpan &sp = spans[tgid.y];
    const uint expert = sp.expert;
    if (expert >= 64) {
        gate = (device const block_iq3_xxs *)expert_weights_ext(expert - 64, p0,p1,p2,p3,p4,p5,p6,p7,p8,p9);
        up = gate + 4096;
    } else {
        gate += expert * 4096;
        up += expert * 4096;
    }
    moe_span_gate_up_iq3_core(x, sp, pairs, gate, up, mid, tgid, tid, sg, shW, shX, shTok, shSlot);
}

inline void moe_span_down_iq3_core(
        device const float *mid, device const MoEGroupSpan &sp, device const MoETokenSlot *pairs,
        device const block_iq3_s *down, device float *projected,
        uint2 tgid, uint tid, ushort sg,
        threadgroup float *shW, threadgroup float *shX, threadgroup uint *shSlot) {
    const uint row0 = tgid.x * 64;
    if (tid < 32) shSlot[tid] = tid < sp.count ? pairs[sp.offset + tid].slot : 0;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    const uint sg_r = (sg >> 1) * 32;
    const uint sg_c = (sg & 1) * 16;
    simdgroup_float8x8 acc[4][2];
    #pragma unroll
    for (int i = 0; i < 4; ++i)
        #pragma unroll
        for (int j = 0; j < 2; ++j)
            acc[i][j] = make_filled_simdgroup_matrix<float, 8, 8>(0.f);

    const uint wr = tid >> 2, wk = (tid & 3) * 8;
    const uint xt = tid >> 2, xk = (tid & 3) * 8;
    const bool validTok = xt < sp.count;
    const uint slotIdx = shSlot[xt];

    for (uint ks = 0; ks < 16; ++ks) {
        const uint qb = ks >> 3, ch = ks & 7;
        #pragma unroll
        for (uint halfR = 0; halfR < 2; ++halfR) {
            const uint lr = wr + halfR * 32;
            float tmp[8];
            iq3s_dequant8(down[(row0 + lr) * 2 + qb], ch, wk, tmp);
            #pragma unroll
            for (uint u = 0; u < 8; ++u) shW[lr * 36 + wk + u] = tmp[u];
        }
        if (validTok) {
            device const float4 *xp = (device const float4 *)(mid + slotIdx * 512 + ks * 32 + xk);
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
    if (validTok) {
        const uint dstBase = slotIdx * 2048 + row0;
        #pragma unroll
        for (uint halfR = 0; halfR < 2; ++halfR) {
            const uint rBase = halfR * 32 + wk;
            #pragma unroll
            for (uint u = 0; u < 8; ++u) projected[dstBase + rBase + u] = shW[(rBase + u) * 36 + xt];
        }
    }
}

kernel void moe_span_down(
        device const float *mid              [[buffer(0)]],
        device const MoEGroupSpan *spans     [[buffer(1)]],
        device const MoETokenSlot *pairs     [[buffer(2)]],
        device const block_iq3_s *down       [[buffer(3)]],
        device float *projected              [[buffer(4)]],
        uint2 tgid [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
    threadgroup float shW[64 * 36], shX[32 * 36];
    threadgroup uint shSlot[32];
    device const MoEGroupSpan &sp = spans[tgid.y];
    moe_span_down_iq3_core(mid, sp, pairs, down + sp.expert * 4096, projected, tgid, tid, sg, shW, shX, shSlot);
}

kernel void moe_span_down_v2(
        device const float *mid              [[buffer(0)]],
        device const MoEGroupSpan *spans     [[buffer(1)]],
        device const MoETokenSlot *pairs     [[buffer(2)]],
        device const block_iq3_s *down       [[buffer(3)]],
        device float *projected              [[buffer(4)]],
        device const uchar *p0 [[buffer(5)]],  device const uchar *p1 [[buffer(6)]],
        device const uchar *p2 [[buffer(7)]],  device const uchar *p3 [[buffer(8)]],
        device const uchar *p4 [[buffer(9)]],  device const uchar *p5 [[buffer(10)]],
        device const uchar *p6 [[buffer(11)]], device const uchar *p7 [[buffer(12)]],
        device const uchar *p8 [[buffer(13)]], device const uchar *p9 [[buffer(14)]],
        uint2 tgid [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
    threadgroup float shW[64 * 36], shX[32 * 36];
    threadgroup uint shSlot[32];
    device const MoEGroupSpan &sp = spans[tgid.y];
    const uint expert = sp.expert;
    if (expert >= 64) {
        auto ptr = expert_weights_ext(expert - 64, p0,p1,p2,p3,p4,p5,p6,p7,p8,p9);
        down = (device const block_iq3_s *)(ptr + 2 * 4096 * 98);
    } else {
        down += expert * 4096;
    }
    moe_span_down_iq3_core(mid, sp, pairs, down, projected, tgid, tid, sg, shW, shX, shSlot);
}

// An older app window can create a new engine after an in-place update.
// It still provides rank-ordered weights and no slot buffer. Keep its ABI.

kernel void mtp_gate_up(
        device const float4 * x               [[buffer(0)]],
        device const block_q8_0 * gate        [[buffer(1)]],
        device const block_q8_0 * up          [[buffer(2)]],
        device const block_q8_0 * shared_gate [[buffer(3)]],
        device const block_q8_0 * shared_up   [[buffer(4)]],
        device float2 * mid                   [[buffer(5)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    mtp_gate_up_impl(x,gate,up,shared_gate,shared_up,mid,gid,sg,lane,gid.y);
}

kernel void mtp_down(
        device const float4 * mid             [[buffer(0)]],
        device const block_q8_0 * down        [[buffer(1)]],
        device const block_q8_0 * shared_down [[buffer(2)]],
        device float4 * projected             [[buffer(3)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    mtp_down_impl(mid,down,shared_down,projected,gid,sg,lane,gid.y);
}
