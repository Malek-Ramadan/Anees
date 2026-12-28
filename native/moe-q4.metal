// Q4_K routed experts. Append after moe.metal for the shared Q8_0 kernels.
// GGUF packing follows ggml-common.h (see LICENSE-ggml). A pair of consecutive
// 32-value groups shares 32 bytes of quants, one group in each nibble.
struct block_q4k {
    half d, dmin;
    ushort scales[6];
    uchar4 qs[32];
};
static_assert(sizeof(block_q4k) == 144, "Invalid Q4_K block packing");

// Use four lanes per pair of groups. Each lane reads eight quant bytes and
// reuses both activation sums for all four dot products in its SIMD group.
struct Q4Inputs {
    float4 lo0, lo1, hi0, hi1;
    float2 sums;
};

inline Q4Inputs q4_inputs(device const float4 *x, uint lane) {
    x += (lane >> 2) * 16 + (lane & 3) * 2;
    Q4Inputs a = {x[0], x[1], x[8], x[9], float2(0)};
    a.sums = float2(dot(a.lo0 + a.lo1, float4(1)), dot(a.hi0 + a.hi1, float4(1)));
    return a;
}

inline float q4_dot16(device const block_q4k &b, uint lane, thread const Q4Inputs &a) {
    const uint pair = (lane >> 2) & 3;
    const uint j = pair & 1;
    ushort s = b.scales[j], m = b.scales[j + 2];
    // The upper two bits in each scale/min byte belong to groups 4..7.
    if (pair >= 2) {
        const ushort packed = b.scales[j + 4];
        s = (packed & 0x0f0fu) | ((s >> 2) & 0x3030u);
        m = ((packed >> 4) & 0x0f0fu) | ((m >> 2) & 0x3030u);
    } else {
        s &= 0x3f3fu;
        m &= 0x3f3fu;
    }
    const uint off = (lane & 15) * 2;
    const uchar4 q0 = b.qs[off], q1 = b.qs[off + 1];
    const float2 qx = float2(
        dot(a.lo0, float4(q0 & 15)) + dot(a.lo1, float4(q1 & 15)),
        dot(a.hi0, float4(q0 >> 4)) + dot(a.hi1, float4(q1 >> 4)));
    return float(b.d)    * dot(qx,     float2(as_type<uchar2>(s)))
         - float(b.dmin) * dot(a.sums, float2(as_type<uchar2>(m)));
}

// Scratch matrices are separate. In the retained banks each expert is
// contiguous, with 4096 blocks per matrix in gate, up, down order.
inline device const block_q4k *q4_retained(uint j, device const block_q4k *p0,
        device const block_q4k *p1, device const block_q4k *p2,
        device const block_q4k *p3, device const block_q4k *p4) {
    constexpr uint stride = 3 * 4096;
    if (j < 4)  return p0 + j * stride;
    if (j < 8)  return p1 + (j - 4) * stride;
    if (j < 11) return p2 + (j - 8) * stride;
    if (j < 12) return p3;
    return p4 + (j - 12) * stride;
}

inline device const block_q4k *q4_retained_ext(uint j,
        device const block_q4k *p0, device const block_q4k *p1,
        device const block_q4k *p2, device const block_q4k *p3,
        device const block_q4k *p4, device const block_q4k *p5,
        device const block_q4k *p6, device const block_q4k *p7,
        device const block_q4k *p8, device const block_q4k *p9) {
    constexpr uint stride = 3 * 4096;
    if (j < 16) return q4_retained(j, p0, p1, p2, p3, p4);
    if (j < 32) return p5 + (j - 16) * stride;
    if (j < 48) return p6 + (j - 32) * stride;
    if (j < 64) return p7 + (j - 48) * stride;
    if (j < 96) return p8 + (j - 64) * stride;
    return p9 + (j - 96) * stride;
}

// Only the paged kernels remap routed IDs into scratch and retained banks.
// Direct kernels index the original 256 experts in each GGUF tensor.
template<bool paged>
inline void moe_gate_up_q4_impl(
        device const float4 *x, device const uint *ids,
        device const block_q4k *gate, device const block_q4k *up,
        device const block_q8_0 *shared_g, device const block_q8_0 *shared_u,
        device float2 *mid,
        device const block_q4k *p0, device const block_q4k *p1,
        device const block_q4k *p2, device const block_q4k *p3,
        device const block_q4k *p4, uint3 gid, ushort sg, ushort lane) {
    const uint pair = gid.x * 2 + sg;
    x += gid.z * 512;
    mid += (gid.z * 9 + gid.y) * 256 + pair;
    if (gid.y == 8) {
        const uint off = pair * 128;
        moe_store_gate(moe_q8_gate_pair(x, shared_g + off, shared_u + off, lane), mid, lane);
        return;
    }
    const uint expert = ids[gid.z * 8 + gid.y];
    if (paged && expert >= 64) {
        gate = q4_retained(expert - 64, p0, p1, p2, p3, p4);
        up = gate + 4096;
    } else {
        gate += expert * 4096;
        up += expert * 4096;
    }
    float4 acc = 0;
    #pragma clang loop unroll(disable)
    for (uint i = 0; i < 4; ++i) {
        const uint ib = pair * 16 + i * 2 + (lane >> 4);
        const Q4Inputs a = q4_inputs(x + i * 128, lane);
        acc.x += q4_dot16(gate[ib], lane, a);
        acc.y += q4_dot16(up[ib], lane, a);
        acc.z += q4_dot16(gate[ib + 8], lane, a);
        acc.w += q4_dot16(up[ib + 8], lane, a);
    }
    moe_store_gate(acc, mid, lane);
}

kernel void moe_gate_up_q4(
        device const float4 *x             [[buffer(0)]],
        device const uint *ids             [[buffer(1)]],
        device const block_q4k *gate       [[buffer(2)]],
        device const block_q4k *up         [[buffer(3)]],
        device const block_q8_0 *shared_g  [[buffer(4)]],
        device const block_q8_0 *shared_u  [[buffer(5)]],
        device float2 *mid                 [[buffer(6)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    moe_gate_up_q4_impl<false>(x,ids,gate,up,shared_g,shared_u,mid,
                               nullptr,nullptr,nullptr,nullptr,nullptr,gid,sg,lane);
}

kernel void moe_gate_up_q4_paged(
        device const float4 *x             [[buffer(0)]],
        device const uint *ids             [[buffer(1)]],
        device const block_q4k *gate       [[buffer(2)]],
        device const block_q4k *up         [[buffer(3)]],
        device const block_q8_0 *shared_g  [[buffer(4)]],
        device const block_q8_0 *shared_u  [[buffer(5)]],
        device float2 *mid                 [[buffer(6)]],
        device const block_q4k *p0         [[buffer(7)]],
        device const block_q4k *p1         [[buffer(8)]],
        device const block_q4k *p2         [[buffer(9)]],
        device const block_q4k *p3         [[buffer(10)]],
        device const block_q4k *p4         [[buffer(11)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    moe_gate_up_q4_impl<true>(x,ids,gate,up,shared_g,shared_u,mid,p0,p1,p2,p3,p4,gid,sg,lane);
}

kernel void moe_gate_up_q4_v2(
        device const float4 *x             [[buffer(0)]],
        device const uint *ids             [[buffer(1)]],
        device const block_q4k *gate       [[buffer(2)]],
        device const block_q4k *up         [[buffer(3)]],
        device const block_q8_0 *shared_g  [[buffer(4)]],
        device const block_q8_0 *shared_u  [[buffer(5)]],
        device float2 *mid                 [[buffer(6)]],
        device const block_q4k *p0         [[buffer(7)]],
        device const block_q4k *p1         [[buffer(8)]],
        device const block_q4k *p2         [[buffer(9)]],
        device const block_q4k *p3         [[buffer(10)]],
        device const block_q4k *p4         [[buffer(11)]],
        device const block_q4k *p5         [[buffer(12)]],
        device const block_q4k *p6         [[buffer(13)]],
        device const block_q4k *p7         [[buffer(14)]],
        device const block_q4k *p8         [[buffer(15)]],
        device const block_q4k *p9         [[buffer(16)]],
        constant uint4 &mask               [[buffer(17)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    if (!moe_mask_active(mask, gid.y, gid.z)) return;
    const uint pair = gid.x * 2 + sg;
    x += gid.z * 512;
    mid += (gid.z * 9 + gid.y) * 256 + pair;
    if (gid.y == 8) {
        const uint off = pair * 128;
        moe_store_gate(moe_q8_gate_pair(x, shared_g + off, shared_u + off, lane), mid, lane);
        return;
    }
    const uint expert = ids[gid.z * 8 + gid.y];
    if (expert >= 64) {
        gate = q4_retained_ext(expert - 64, p0, p1, p2, p3, p4, p5, p6, p7, p8, p9);
        up = gate + 4096;
    } else {
        gate += expert * 4096;
        up += expert * 4096;
    }
    float4 acc = 0;
    #pragma clang loop unroll(disable)
    for (uint i = 0; i < 4; ++i) {
        const uint ib = pair * 16 + i * 2 + (lane >> 4);
        const Q4Inputs a = q4_inputs(x + i * 128, lane);
        acc.x += q4_dot16(gate[ib], lane, a);
        acc.y += q4_dot16(up[ib], lane, a);
        acc.z += q4_dot16(gate[ib + 8], lane, a);
        acc.w += q4_dot16(up[ib + 8], lane, a);
    }
    moe_store_gate(acc, mid, lane);
}

template<bool paged>
inline void moe_down_q4_impl(
        device const float4 *mid, device const uint *ids,
        device const block_q4k *down, device const block_q8_0 *shared_d,
        device float4 *projected,
        device const block_q4k *p0, device const block_q4k *p1,
        device const block_q4k *p2, device const block_q4k *p3,
        device const block_q4k *p4, uint3 gid, ushort sg, ushort lane) {
    const uint row4 = 2 * gid.x + sg;
    const uint slot = 9 * gid.z + gid.y;
    mid += slot * 128;
    float4 acc;
    if (gid.y == 8) {
        acc = moe_q8_down_rows(mid, shared_d + row4 * 64, lane);
    } else {
        const uint expert = ids[gid.z * 8 + gid.y];
        down = paged && expert >= 64 ? q4_retained(expert - 64, p0, p1, p2, p3, p4) + 8192
                                     : down + expert * 4096;
        const uint base = row4 * 8 + (lane >> 4);
        const Q4Inputs a = q4_inputs(mid, lane);
        #pragma unroll
        for (uint r = 0; r < 4; ++r) acc[r] = q4_dot16(down[base + 2 * r], lane, a);
    }
    const float4 value = simd_sum(acc);
    if (lane == 0) projected[slot * 512 + row4] = value;
}

kernel void moe_down_q4(
        device const float4 *mid           [[buffer(0)]],
        device const uint *ids             [[buffer(1)]],
        device const block_q4k *down       [[buffer(2)]],
        device const block_q8_0 *shared_d  [[buffer(3)]],
        device float4 *projected           [[buffer(4)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    moe_down_q4_impl<false>(mid,ids,down,shared_d,projected,
                            nullptr,nullptr,nullptr,nullptr,nullptr,gid,sg,lane);
}

kernel void moe_down_q4_paged(
        device const float4 *mid           [[buffer(0)]],
        device const uint *ids             [[buffer(1)]],
        device const block_q4k *down       [[buffer(2)]],
        device const block_q8_0 *shared_d  [[buffer(3)]],
        device float4 *projected           [[buffer(4)]],
        device const block_q4k *p0         [[buffer(5)]],
        device const block_q4k *p1         [[buffer(6)]],
        device const block_q4k *p2         [[buffer(7)]],
        device const block_q4k *p3         [[buffer(8)]],
        device const block_q4k *p4         [[buffer(9)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    moe_down_q4_impl<true>(mid,ids,down,shared_d,projected,p0,p1,p2,p3,p4,gid,sg,lane);
}

kernel void moe_down_q4_v2(
        device const float4 *mid           [[buffer(0)]],
        device const uint *ids             [[buffer(1)]],
        device const block_q4k *down       [[buffer(2)]],
        device const block_q8_0 *shared_d  [[buffer(3)]],
        device float4 *projected           [[buffer(4)]],
        device const block_q4k *p0         [[buffer(5)]],
        device const block_q4k *p1         [[buffer(6)]],
        device const block_q4k *p2         [[buffer(7)]],
        device const block_q4k *p3         [[buffer(8)]],
        device const block_q4k *p4         [[buffer(9)]],
        device const block_q4k *p5         [[buffer(10)]],
        device const block_q4k *p6         [[buffer(11)]],
        device const block_q4k *p7         [[buffer(12)]],
        device const block_q4k *p8         [[buffer(13)]],
        device const block_q4k *p9         [[buffer(14)]],
        constant uint4 &mask               [[buffer(15)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    if (!moe_mask_active(mask, gid.y, gid.z)) return;
    const uint row4 = 2 * gid.x + sg;
    const uint slot = 9 * gid.z + gid.y;
    mid += slot * 128;
    float4 acc;
    if (gid.y == 8) {
        acc = moe_q8_down_rows(mid, shared_d + row4 * 64, lane);
    } else {
        const uint expert = ids[gid.z * 8 + gid.y];
        down = expert >= 64 ? q4_retained_ext(expert - 64, p0, p1, p2, p3, p4, p5, p6, p7, p8, p9) + 8192
                            : down + expert * 4096;
        const uint base = row4 * 8 + (lane >> 4);
        const Q4Inputs a = q4_inputs(mid, lane);
        #pragma unroll
        for (uint r = 0; r < 4; ++r) acc[r] = q4_dot16(down[base + 2 * r], lane, a);
    }
    const float4 value = simd_sum(acc);
    if (lane == 0) projected[slot * 512 + row4] = value;
}

inline void moe_group_gate_up_q4_core(
        device const float4 *x,
        device const MoEGroupItem &item,
        device const block_q4k *gate,
        device const block_q4k *up,
        device float2 *mid,
        uint pair, ushort lane) {
    x += item.token * 512;
    mid += item.slot * 256 + pair;
    float4 acc = 0;
    #pragma clang loop unroll(disable)
    for (uint i = 0; i < 4; ++i) {
        const uint ib = pair * 16 + i * 2 + (lane >> 4);
        const Q4Inputs a = q4_inputs(x + i * 128, lane);
        acc.x += q4_dot16(gate[ib], lane, a);
        acc.y += q4_dot16(up[ib], lane, a);
        acc.z += q4_dot16(gate[ib + 8], lane, a);
        acc.w += q4_dot16(up[ib + 8], lane, a);
    }
    moe_store_gate(acc, mid, lane);
}

kernel void moe_group_gate_up_q4(
        device const float4 *x             [[buffer(0)]],
        device const MoEGroupItem *items   [[buffer(1)]],
        device const block_q4k *gate       [[buffer(2)]],
        device const block_q4k *up         [[buffer(3)]],
        device float2 *mid                 [[buffer(4)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    device const MoEGroupItem &item = items[gid.y];
    const uint expert = item.expert;
    moe_group_gate_up_q4_core(x, item, gate + expert * 4096, up + expert * 4096, mid, gid.x * 2 + sg, lane);
}

kernel void moe_group_gate_up_q4_v2(
        device const float4 *x             [[buffer(0)]],
        device const MoEGroupItem *items   [[buffer(1)]],
        device const block_q4k *gate       [[buffer(2)]],
        device const block_q4k *up         [[buffer(3)]],
        device float2 *mid                 [[buffer(4)]],
        device const block_q4k *p0 [[buffer(5)]],  device const block_q4k *p1 [[buffer(6)]],
        device const block_q4k *p2 [[buffer(7)]],  device const block_q4k *p3 [[buffer(8)]],
        device const block_q4k *p4 [[buffer(9)]],  device const block_q4k *p5 [[buffer(10)]],
        device const block_q4k *p6 [[buffer(11)]], device const block_q4k *p7 [[buffer(12)]],
        device const block_q4k *p8 [[buffer(13)]], device const block_q4k *p9 [[buffer(14)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    device const MoEGroupItem &item = items[gid.y];
    const uint expert = item.expert;
    if (expert >= 64) {
        gate = q4_retained_ext(expert - 64, p0,p1,p2,p3,p4,p5,p6,p7,p8,p9);
        up = gate + 4096;
    } else {
        gate += expert * 4096;
        up += expert * 4096;
    }
    moe_group_gate_up_q4_core(x, item, gate, up, mid, gid.x * 2 + sg, lane);
}

inline void moe_group_down_q4_core(
        device const float4 *mid,
        device const MoEGroupItem &item,
        device const block_q4k *down,
        device float4 *projected,
        uint row4, ushort lane) {
    mid += item.slot * 128;
    const uint base = row4 * 8 + (lane >> 4);
    const Q4Inputs a = q4_inputs(mid, lane);
    float4 acc;
    #pragma unroll
    for (uint r = 0; r < 4; ++r) acc[r] = q4_dot16(down[base + 2 * r], lane, a);
    const float4 value = simd_sum(acc);
    if (lane == 0) projected[item.slot * 512 + row4] = value;
}

kernel void moe_group_down_q4(
        device const float4 *mid           [[buffer(0)]],
        device const MoEGroupItem *items   [[buffer(1)]],
        device const block_q4k *down       [[buffer(2)]],
        device float4 *projected           [[buffer(3)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    device const MoEGroupItem &item = items[gid.y];
    moe_group_down_q4_core(mid, item, down + item.expert * 4096, projected, 2 * gid.x + sg, lane);
}

kernel void moe_group_down_q4_v2(
        device const float4 *mid           [[buffer(0)]],
        device const MoEGroupItem *items   [[buffer(1)]],
        device const block_q4k *down       [[buffer(2)]],
        device float4 *projected           [[buffer(3)]],
        device const block_q4k *p0 [[buffer(4)]],  device const block_q4k *p1 [[buffer(5)]],
        device const block_q4k *p2 [[buffer(6)]],  device const block_q4k *p3 [[buffer(7)]],
        device const block_q4k *p4 [[buffer(8)]],  device const block_q4k *p5 [[buffer(9)]],
        device const block_q4k *p6 [[buffer(10)]], device const block_q4k *p7 [[buffer(11)]],
        device const block_q4k *p8 [[buffer(12)]], device const block_q4k *p9 [[buffer(13)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    device const MoEGroupItem &item = items[gid.y];
    const uint expert = item.expert;
    down = expert >= 64 ? q4_retained_ext(expert - 64, p0,p1,p2,p3,p4,p5,p6,p7,p8,p9) + 8192
                        : down + expert * 4096;
    moe_group_down_q4_core(mid, item, down, projected, 2 * gid.x + sg, lane);
}

inline void q4_dequant8(device const block_q4k &b, uint g, uint off8, thread float *dst) {
    const uint pair = g >> 1;
    const uint hi = g & 1;
    const uint j = pair & 1;
    ushort s = b.scales[j], m = b.scales[j + 2];
    if (pair >= 2) {
        const ushort packed = b.scales[j + 4];
        s = (packed & 0x0f0fu) | ((s >> 2) & 0x3030u);
        m = ((packed >> 4) & 0x0f0fu) | ((m >> 2) & 0x3030u);
    } else {
        s &= 0x3f3fu;
        m &= 0x3f3fu;
    }
    const uchar2 sc2 = as_type<uchar2>(s);
    const uchar2 mn2 = as_type<uchar2>(m);
    const float sc = float(b.d) * float(hi ? sc2.y : sc2.x);
    const float mn = float(b.dmin) * float(hi ? mn2.y : mn2.x);
    const uint qidx = pair * 8 + (off8 >> 2);
    const uchar4 q0 = b.qs[qidx], q1 = b.qs[qidx + 1];
    const float4 v0 = float4(hi ? (q0 >> 4) : (q0 & 15)) * sc - mn;
    const float4 v1 = float4(hi ? (q1 >> 4) : (q1 & 15)) * sc - mn;
    dst[0] = v0.x; dst[1] = v0.y; dst[2] = v0.z; dst[3] = v0.w;
    dst[4] = v1.x; dst[5] = v1.y; dst[6] = v1.z; dst[7] = v1.w;
}

inline void moe_span_gate_up_q4_core(
        device const float *x, device const MoEGroupSpan &sp, device const MoETokenSlot *pairs,
        device const block_q4k *gate, device const block_q4k *up, device float *mid,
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
        const uint qb = ks >> 3, g = ks & 7;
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
        q4_dequant8(gate[(row0 + wr) * 8 + qb], g, wk, tmp);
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
        q4_dequant8(up[(row0 + wr) * 8 + qb], g, wk, tmp);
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

kernel void moe_span_gate_up_q4(
        device const float *x                [[buffer(0)]],
        device const MoEGroupSpan *spans     [[buffer(1)]],
        device const MoETokenSlot *pairs     [[buffer(2)]],
        device const block_q4k *gate         [[buffer(3)]],
        device const block_q4k *up           [[buffer(4)]],
        device float *mid                    [[buffer(5)]],
        uint2 tgid [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
    threadgroup float shW[32 * 36], shX[32 * 36];
    threadgroup uint shTok[32], shSlot[32];
    device const MoEGroupSpan &sp = spans[tgid.y];
    const uint expert = sp.expert;
    moe_span_gate_up_q4_core(x, sp, pairs, gate + expert * 4096, up + expert * 4096, mid, tgid, tid, sg, shW, shX, shTok, shSlot);
}

kernel void moe_span_gate_up_q4_v2(
        device const float *x                [[buffer(0)]],
        device const MoEGroupSpan *spans     [[buffer(1)]],
        device const MoETokenSlot *pairs     [[buffer(2)]],
        device const block_q4k *gate         [[buffer(3)]],
        device const block_q4k *up           [[buffer(4)]],
        device float *mid                    [[buffer(5)]],
        device const block_q4k *p0 [[buffer(6)]],  device const block_q4k *p1 [[buffer(7)]],
        device const block_q4k *p2 [[buffer(8)]],  device const block_q4k *p3 [[buffer(9)]],
        device const block_q4k *p4 [[buffer(10)]], device const block_q4k *p5 [[buffer(11)]],
        device const block_q4k *p6 [[buffer(12)]], device const block_q4k *p7 [[buffer(13)]],
        device const block_q4k *p8 [[buffer(14)]], device const block_q4k *p9 [[buffer(15)]],
        uint2 tgid [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
    threadgroup float shW[32 * 36], shX[32 * 36];
    threadgroup uint shTok[32], shSlot[32];
    device const MoEGroupSpan &sp = spans[tgid.y];
    const uint expert = sp.expert;
    if (expert >= 64) {
        gate = q4_retained_ext(expert - 64, p0,p1,p2,p3,p4,p5,p6,p7,p8,p9);
        up = gate + 4096;
    } else {
        gate += expert * 4096;
        up += expert * 4096;
    }
    moe_span_gate_up_q4_core(x, sp, pairs, gate, up, mid, tgid, tid, sg, shW, shX, shTok, shSlot);
}

inline void moe_span_down_q4_core(
        device const float *mid, device const MoEGroupSpan &sp, device const MoETokenSlot *pairs,
        device const block_q4k *down, device float *projected,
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
        const uint qb = ks >> 3, g = ks & 7;
        #pragma unroll
        for (uint halfR = 0; halfR < 2; ++halfR) {
            const uint lr = wr + halfR * 32;
            float tmp[8];
            q4_dequant8(down[(row0 + lr) * 2 + qb], g, wk, tmp);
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

kernel void moe_span_down_q4(
        device const float *mid              [[buffer(0)]],
        device const MoEGroupSpan *spans     [[buffer(1)]],
        device const MoETokenSlot *pairs     [[buffer(2)]],
        device const block_q4k *down         [[buffer(3)]],
        device float *projected              [[buffer(4)]],
        uint2 tgid [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
    threadgroup float shW[64 * 36], shX[32 * 36];
    threadgroup uint shSlot[32];
    device const MoEGroupSpan &sp = spans[tgid.y];
    moe_span_down_q4_core(mid, sp, pairs, down + sp.expert * 4096, projected, tgid, tid, sg, shW, shX, shSlot);
}

kernel void moe_span_down_q4_v2(
        device const float *mid              [[buffer(0)]],
        device const MoEGroupSpan *spans     [[buffer(1)]],
        device const MoETokenSlot *pairs     [[buffer(2)]],
        device const block_q4k *down         [[buffer(3)]],
        device float *projected              [[buffer(4)]],
        device const block_q4k *p0 [[buffer(5)]],  device const block_q4k *p1 [[buffer(6)]],
        device const block_q4k *p2 [[buffer(7)]],  device const block_q4k *p3 [[buffer(8)]],
        device const block_q4k *p4 [[buffer(9)]],  device const block_q4k *p5 [[buffer(10)]],
        device const block_q4k *p6 [[buffer(11)]], device const block_q4k *p7 [[buffer(12)]],
        device const block_q4k *p8 [[buffer(13)]], device const block_q4k *p9 [[buffer(14)]],
        uint2 tgid [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
    threadgroup float shW[64 * 36], shX[32 * 36];
    threadgroup uint shSlot[32];
    device const MoEGroupSpan &sp = spans[tgid.y];
    const uint expert = sp.expert;
    down = expert >= 64 ? q4_retained_ext(expert - 64, p0,p1,p2,p3,p4,p5,p6,p7,p8,p9) + 8192
                        : down + expert * 4096;
    moe_span_down_q4_core(mid, sp, pairs, down, projected, tgid, tid, sg, shW, shX, shSlot);
}
