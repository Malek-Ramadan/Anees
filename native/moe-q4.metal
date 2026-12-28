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
    if (j < 24) return p5 + (j - 16) * stride;
    if (j < 32) return p6 + (j - 24) * stride;
    if (j < 48) return p7 + (j - 32) * stride;
    if (j < 64) return p8 + (j - 48) * stride;
    return p9 + (j - 64) * stride;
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
