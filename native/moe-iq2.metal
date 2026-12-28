// IQ2_XS layout and codebook from ggml/src/ggml-common.h at 1579b0254.
// Copyright (c) 2023-2026 The ggml authors, MIT, see LICENSE-ggml.
// Append after moe.metal for IQ3_XXS, sign decoding and shared Q8 projections.
struct block_iq2_xs {
    half d;
    ushort qs[32];
    uchar scales[8];
};
static_assert(sizeof(block_iq2_xs) == 74, "Invalid IQ2_XS packing");

constant ulong iq2xs_grid[512] = {
    0x0808080808080808, 0x080808080808082b, 0x0808080808081919, 0x0808080808082b08,
    0x0808080808082b2b, 0x0808080808190819, 0x0808080808191908, 0x080808080819192b,
    0x0808080808192b19, 0x08080808082b0808, 0x08080808082b082b, 0x08080808082b1919,
    0x08080808082b2b08, 0x0808080819080819, 0x0808080819081908, 0x080808081908192b,
    0x0808080819082b19, 0x0808080819190808, 0x080808081919082b, 0x0808080819191919,
    0x0808080819192b08, 0x08080808192b0819, 0x08080808192b1908, 0x080808082b080808,
    0x080808082b08082b, 0x080808082b081919, 0x080808082b082b08, 0x080808082b190819,
    0x080808082b191908, 0x080808082b192b19, 0x080808082b2b0808, 0x0808081908080819,
    0x0808081908081908, 0x080808190808192b, 0x0808081908082b19, 0x0808081908190808,
    0x080808190819082b, 0x0808081908191919, 0x0808081908192b08, 0x0808081908192b2b,
    0x08080819082b0819, 0x08080819082b1908, 0x0808081919080808, 0x080808191908082b,
    0x0808081919081919, 0x0808081919082b08, 0x0808081919190819, 0x0808081919191908,
    0x08080819192b0808, 0x08080819192b2b08, 0x080808192b080819, 0x080808192b081908,
    0x080808192b190808, 0x0808082b08080808, 0x0808082b0808082b, 0x0808082b08081919,
    0x0808082b08082b08, 0x0808082b08190819, 0x0808082b08191908, 0x0808082b082b0808,
    0x0808082b19080819, 0x0808082b19081908, 0x0808082b19190808, 0x0808082b19191919,
    0x0808082b2b080808, 0x0808082b2b082b2b, 0x0808190808080819, 0x0808190808081908,
    0x080819080808192b, 0x0808190808082b19, 0x0808190808190808, 0x080819080819082b,
    0x0808190808191919, 0x0808190808192b08, 0x08081908082b0819, 0x08081908082b1908,
    0x0808190819080808, 0x080819081908082b, 0x0808190819081919, 0x0808190819082b08,
    0x0808190819190819, 0x0808190819191908, 0x080819081919192b, 0x08081908192b0808,
    0x080819082b080819, 0x080819082b081908, 0x080819082b190808, 0x0808191908080808,
    0x080819190808082b, 0x0808191908081919, 0x0808191908082b08, 0x0808191908190819,
    0x0808191908191908, 0x08081919082b0808, 0x0808191919080819, 0x0808191919081908,
    0x0808191919190808, 0x08081919192b0819, 0x080819192b080808, 0x0808192b08080819,
    0x0808192b08081908, 0x0808192b08190808, 0x0808192b082b192b, 0x0808192b19080808,
    0x0808192b1908082b, 0x0808192b2b081908, 0x08082b0808080808, 0x08082b080808082b,
    0x08082b0808081919, 0x08082b0808082b08, 0x08082b0808082b2b, 0x08082b0808190819,
    0x08082b0808191908, 0x08082b08082b0808, 0x08082b08082b1919, 0x08082b0819080819,
    0x08082b0819081908, 0x08082b0819190808, 0x08082b0819192b08, 0x08082b082b080808,
    0x08082b082b2b0808, 0x08082b082b2b2b2b, 0x08082b1908080819, 0x08082b1908081908,
    0x08082b1908190808, 0x08082b1919080808, 0x08082b192b080819, 0x08082b192b082b19,
    0x08082b2b08080808, 0x08082b2b082b0808, 0x08082b2b082b2b08, 0x08082b2b2b19192b,
    0x08082b2b2b2b0808, 0x0819080808080819, 0x0819080808081908, 0x081908080808192b,
    0x0819080808082b19, 0x0819080808190808, 0x081908080819082b, 0x0819080808191919,
    0x0819080808192b08, 0x08190808082b0819, 0x08190808082b1908, 0x0819080819080808,
    0x081908081908082b, 0x0819080819081919, 0x0819080819082b08, 0x0819080819190819,
    0x0819080819191908, 0x08190808192b0808, 0x08190808192b2b2b, 0x081908082b080819,
    0x081908082b081908, 0x081908082b190808, 0x0819081908080808, 0x081908190808082b,
    0x0819081908081919, 0x0819081908082b08, 0x0819081908190819, 0x0819081908191908,
    0x08190819082b0808, 0x0819081919080819, 0x0819081919081908, 0x0819081919190808,
    0x081908192b080808, 0x081908192b191908, 0x081908192b19192b, 0x0819082b08080819,
    0x0819082b08081908, 0x0819082b0808192b, 0x0819082b08190808, 0x0819082b19080808,
    0x0819082b192b0808, 0x0819190808080808, 0x081919080808082b, 0x0819190808081919,
    0x0819190808082b08, 0x0819190808190819, 0x0819190808191908, 0x08191908082b0808,
    0x0819190819080819, 0x0819190819081908, 0x0819190819082b19, 0x0819190819190808,
    0x08191908192b1908, 0x081919082b080808, 0x0819191908080819, 0x0819191908081908,
    0x0819191908190808, 0x0819191919080808, 0x0819192b08080808, 0x0819192b08191908,
    0x0819192b19082b19, 0x08192b0808080819, 0x08192b0808081908, 0x08192b0808190808,
    0x08192b080819082b, 0x08192b0819080808, 0x08192b0819191908, 0x08192b082b08192b,
    0x08192b1908080808, 0x08192b1908081919, 0x08192b19192b192b, 0x08192b2b19190819,
    0x08192b2b2b2b2b19, 0x082b080808080808, 0x082b08080808082b, 0x082b080808081919,
    0x082b080808082b08, 0x082b080808082b2b, 0x082b080808190819, 0x082b080808191908,
    0x082b0808082b0808, 0x082b080819080819, 0x082b080819081908, 0x082b080819190808,
    0x082b08082b080808, 0x082b08082b2b0808, 0x082b081908080819, 0x082b081908081908,
    0x082b081908190808, 0x082b081919080808, 0x082b081919082b08, 0x082b0819192b1919,
    0x082b082b08080808, 0x082b082b082b082b, 0x082b082b2b080808, 0x082b082b2b2b2b08,
    0x082b190808080819, 0x082b190808081908, 0x082b190808190808, 0x082b1908082b2b19,
    0x082b190819080808, 0x082b191908080808, 0x082b191919080819, 0x082b19191919082b,
    0x082b19192b192b19, 0x082b192b08080819, 0x082b192b08192b2b, 0x082b192b2b2b192b,
    0x082b2b0808080808, 0x082b2b0808082b08, 0x082b2b0808082b2b, 0x082b2b08082b0808,
    0x082b2b0819191919, 0x082b2b082b082b08, 0x082b2b082b2b082b, 0x082b2b19192b2b08,
    0x082b2b192b190808, 0x082b2b2b08082b08, 0x082b2b2b082b0808, 0x082b2b2b2b08082b,
    0x082b2b2b2b082b08, 0x082b2b2b2b082b2b, 0x1908080808080819, 0x1908080808081908,
    0x190808080808192b, 0x1908080808082b19, 0x1908080808190808, 0x190808080819082b,
    0x1908080808191919, 0x1908080808192b08, 0x19080808082b0819, 0x19080808082b1908,
    0x1908080819080808, 0x190808081908082b, 0x1908080819081919, 0x1908080819082b08,
    0x1908080819082b2b, 0x1908080819190819, 0x1908080819191908, 0x19080808192b0808,
    0x19080808192b1919, 0x190808082b080819, 0x190808082b081908, 0x190808082b190808,
    0x1908081908080808, 0x190808190808082b, 0x1908081908081919, 0x1908081908082b08,
    0x1908081908190819, 0x1908081908191908, 0x19080819082b0808, 0x1908081919080819,
    0x1908081919081908, 0x1908081919190808, 0x190808192b080808, 0x190808192b081919,
    0x190808192b2b082b, 0x1908082b08080819, 0x1908082b08081908, 0x1908082b08190808,
    0x1908082b0819082b, 0x1908082b082b2b19, 0x1908082b19080808, 0x1908190808080808,
    0x190819080808082b, 0x1908190808081919, 0x1908190808082b08, 0x1908190808190819,
    0x1908190808191908, 0x1908190808192b19, 0x19081908082b0808, 0x1908190819080819,
    0x1908190819081908, 0x1908190819190808, 0x190819082b080808, 0x190819082b191908,
    0x1908191908080819, 0x1908191908081908, 0x1908191908190808, 0x19081919082b1908,
    0x1908191919080808, 0x190819192b192b2b, 0x1908192b08080808, 0x1908192b08082b2b,
    0x1908192b19081908, 0x1908192b19190808, 0x19082b0808080819, 0x19082b0808081908,
    0x19082b0808190808, 0x19082b0819080808, 0x19082b0819081919, 0x19082b0819191908,
    0x19082b08192b082b, 0x19082b1908080808, 0x19082b1908190819, 0x19082b1919081908,
    0x19082b1919190808, 0x19082b19192b2b19, 0x19082b2b08081908, 0x1919080808080808,
    0x191908080808082b, 0x1919080808081919, 0x1919080808082b08, 0x1919080808190819,
    0x1919080808191908, 0x19190808082b0808, 0x19190808082b2b08, 0x1919080819080819,
    0x1919080819081908, 0x1919080819190808, 0x191908082b080808, 0x1919081908080819,
    0x1919081908081908, 0x1919081908190808, 0x1919081908191919, 0x1919081919080808,
    0x191908191908082b, 0x1919082b08080808, 0x1919082b19081908, 0x1919082b2b2b2b2b,
    0x1919190808080819, 0x1919190808081908, 0x1919190808190808, 0x19191908082b0819,
    0x1919190819080808, 0x19191908192b0808, 0x191919082b080819, 0x191919082b2b0819,
    0x1919191908080808, 0x1919191908082b08, 0x191919192b080808, 0x191919192b082b08,
    0x1919192b082b0819, 0x1919192b192b2b08, 0x1919192b2b2b0819, 0x19192b0808080808,
    0x19192b0808191908, 0x19192b0819080819, 0x19192b0819190808, 0x19192b082b192b19,
    0x19192b1908192b2b, 0x19192b1919080808, 0x19192b191908082b, 0x19192b2b2b081919,
    0x192b080808080819, 0x192b080808081908, 0x192b080808190808, 0x192b080819080808,
    0x192b080819191908, 0x192b0808192b082b, 0x192b08082b08192b, 0x192b08082b2b2b19,
    0x192b081908080808, 0x192b082b082b1908, 0x192b082b19082b2b, 0x192b082b2b19082b,
    0x192b190808080808, 0x192b19080819192b, 0x192b191908190808, 0x192b191919080808,
    0x192b191919081919, 0x192b19192b2b1908, 0x192b2b0808080819, 0x192b2b08192b2b2b,
    0x192b2b19082b1919, 0x192b2b2b0808192b, 0x192b2b2b19191908, 0x192b2b2b192b082b,
    0x2b08080808080808, 0x2b0808080808082b, 0x2b08080808081919, 0x2b08080808082b08,
    0x2b08080808190819, 0x2b08080808191908, 0x2b080808082b0808, 0x2b080808082b2b2b,
    0x2b08080819080819, 0x2b08080819081908, 0x2b08080819190808, 0x2b0808082b080808,
    0x2b0808082b08082b, 0x2b0808082b2b2b08, 0x2b0808082b2b2b2b, 0x2b08081908080819,
    0x2b08081908081908, 0x2b0808190808192b, 0x2b08081908190808, 0x2b08081919080808,
    0x2b08081919190819, 0x2b08081919192b19, 0x2b08082b08080808, 0x2b08082b082b0808,
    0x2b08082b2b080808, 0x2b08082b2b08082b, 0x2b08082b2b2b0808, 0x2b08082b2b2b2b08,
    0x2b08190808080819, 0x2b08190808081908, 0x2b08190808190808, 0x2b0819080819082b,
    0x2b08190808191919, 0x2b08190819080808, 0x2b081908192b0808, 0x2b0819082b082b19,
    0x2b08191908080808, 0x2b08191919081908, 0x2b0819192b2b1919, 0x2b08192b08192b08,
    0x2b08192b192b2b2b, 0x2b082b0808080808, 0x2b082b0808082b08, 0x2b082b08082b1919,
    0x2b082b0819192b2b, 0x2b082b082b080808, 0x2b082b082b08082b, 0x2b082b082b2b2b08,
    0x2b082b190808192b, 0x2b082b2b082b082b, 0x2b082b2b2b080808, 0x2b082b2b2b082b08,
    0x2b082b2b2b19192b, 0x2b082b2b2b2b2b08, 0x2b19080808080819, 0x2b19080808081908,
    0x2b19080808190808, 0x2b19080819080808, 0x2b1908081919192b, 0x2b1908082b081908,
    0x2b19081908080808, 0x2b190819082b082b, 0x2b190819192b1908, 0x2b19082b1919192b,
    0x2b19082b2b082b19, 0x2b19190808080808, 0x2b19190808081919, 0x2b19190819081908,
    0x2b19190819190808, 0x2b19190819192b08, 0x2b191919082b2b19, 0x2b1919192b190808,
    0x2b1919192b19082b, 0x2b19192b19080819, 0x2b192b0819190819, 0x2b192b082b2b192b,
    0x2b192b1919082b19, 0x2b192b2b08191919, 0x2b192b2b192b0808, 0x2b2b080808080808,
    0x2b2b08080808082b, 0x2b2b080808082b08, 0x2b2b080808082b2b, 0x2b2b0808082b0808,
    0x2b2b0808082b2b2b, 0x2b2b08082b2b0808, 0x2b2b081919190819, 0x2b2b081919192b19,
    0x2b2b08192b2b192b, 0x2b2b082b08080808, 0x2b2b082b0808082b, 0x2b2b082b08082b08,
    0x2b2b082b082b2b2b, 0x2b2b082b2b080808, 0x2b2b082b2b2b0808, 0x2b2b190819080808,
    0x2b2b19082b191919, 0x2b2b192b192b1919, 0x2b2b192b2b192b08, 0x2b2b2b0808082b2b,
    0x2b2b2b08082b0808, 0x2b2b2b08082b082b, 0x2b2b2b08082b2b08, 0x2b2b2b082b2b0808,
    0x2b2b2b082b2b2b08, 0x2b2b2b1908081908, 0x2b2b2b192b081908, 0x2b2b2b192b08192b,
    0x2b2b2b2b082b2b08, 0x2b2b2b2b082b2b2b, 0x2b2b2b2b2b190819, 0x2b2b2b2b2b2b2b2b,
};

// A 16-bit group holds a 9-bit codebook index and a 7-bit sign index.
// Two adjacent groups of eight values share one scale nibble.
inline float iq2_xs_16(device const block_iq2_xs &b, uint part, thread const float4 *a) {
    const uint scale = (b.scales[part >> 1] >> ((part & 1) * 4)) & 15;
    float2 sums = 0;
    #pragma unroll
    for (uint i = 0; i < 2; ++i) {
        const ushort q = b.qs[2 * part + i];
        const uint2 grid = as_type<uint2>(iq2xs_grid[q & 511]);
        const uint2 mask = as_type<uint2>(ksigns64[q >> 9]);
        sums.x += dot(a[2 * i],     moe_signed_grid(grid.x, mask.x));
        sums.y += dot(a[2 * i + 1], moe_signed_grid(grid.y, mask.y));
    }
    return float(b.d) * (0.5f + float(scale)) * (sums.x + sums.y);
}

// In each retained slot the IQ2_XS gate and up matrices precede the
// IQ3_XXS down matrix. The five bank boundaries match ExpertCache::limits.
inline device const uchar *iq2_retained(uint id, device const uchar *p0,
        device const uchar *p1, device const uchar *p2,
        device const uchar *p3, device const uchar *p4) {
    constexpr uint stride = 4096 * (2 * sizeof(block_iq2_xs) + sizeof(block_iq3_xxs));
    if (id < 4)  return p0 + id * stride;
    if (id < 8)  return p1 + (id - 4) * stride;
    if (id < 11) return p2 + (id - 8) * stride;
    if (id < 12) return p3;
    return p4 + (id - 12) * stride;
}

inline device const uchar *iq2_retained_ext(uint id,
        device const uchar *p0, device const uchar *p1, device const uchar *p2,
        device const uchar *p3, device const uchar *p4, device const uchar *p5,
        device const uchar *p6, device const uchar *p7, device const uchar *p8,
        device const uchar *p9) {
    constexpr uint stride = 4096 * (2 * sizeof(block_iq2_xs) + sizeof(block_iq3_xxs));
    if (id < 16) return iq2_retained(id, p0, p1, p2, p3, p4);
    if (id < 24) return p5 + (id - 16) * stride;
    if (id < 32) return p6 + (id - 24) * stride;
    if (id < 48) return p7 + (id - 32) * stride;
    if (id < 64) return p8 + (id - 48) * stride;
    return p9 + (id - 64) * stride;
}

template<bool paged>
inline void moe_gate_up_iq2_impl(
        device const float4 *x, device const uint *ids,
        device const block_iq2_xs *gate, device const block_iq2_xs *up,
        device const block_q8_0 *shared_g, device const block_q8_0 *shared_u,
        device float2 *mid, device const uchar *p0, device const uchar *p1,
        device const uchar *p2, device const uchar *p3, device const uchar *p4,
        uint3 gid, ushort sg, ushort lane) {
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
        gate = (device const block_iq2_xs *)iq2_retained(expert - 64, p0, p1, p2, p3, p4);
        up = gate + 4096;
    } else {
        gate += expert * 4096;
        up += expert * 4096;
    }
    float4 acc = 0;
    #pragma clang loop unroll(disable)
    for (uint i = 0; i < 4; ++i) {
        const uint ib = pair * 16 + i * 2 + (lane >> 4);
        float4 a[4];
        #pragma unroll
        for (uint j = 0; j < 4; ++j) a[j] = x[i * 128 + 4 * lane + j];
        acc.x += iq2_xs_16(gate[ib],     lane & 15, a);
        acc.y += iq2_xs_16(up[ib],       lane & 15, a);
        acc.z += iq2_xs_16(gate[ib + 8], lane & 15, a);
        acc.w += iq2_xs_16(up[ib + 8],   lane & 15, a);
    }
    moe_store_gate(acc * 0.25f, mid, lane);
}

kernel void moe_gate_up_iq2(
        device const float4 *x             [[buffer(0)]],
        device const uint *ids             [[buffer(1)]],
        device const block_iq2_xs *gate    [[buffer(2)]],
        device const block_iq2_xs *up      [[buffer(3)]],
        device const block_q8_0 *shared_g  [[buffer(4)]],
        device const block_q8_0 *shared_u  [[buffer(5)]],
        device float2 *mid                 [[buffer(6)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    moe_gate_up_iq2_impl<false>(x,ids,gate,up,shared_g,shared_u,mid,
                                nullptr,nullptr,nullptr,nullptr,nullptr,gid,sg,lane);
}

kernel void moe_gate_up_iq2_paged(
        device const float4 *x             [[buffer(0)]],
        device const uint *ids             [[buffer(1)]],
        device const block_iq2_xs *gate    [[buffer(2)]],
        device const block_iq2_xs *up      [[buffer(3)]],
        device const block_q8_0 *shared_g  [[buffer(4)]],
        device const block_q8_0 *shared_u  [[buffer(5)]],
        device float2 *mid                 [[buffer(6)]],
        device const uchar *p0             [[buffer(7)]],
        device const uchar *p1             [[buffer(8)]],
        device const uchar *p2             [[buffer(9)]],
        device const uchar *p3             [[buffer(10)]],
        device const uchar *p4             [[buffer(11)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    moe_gate_up_iq2_impl<true>(x,ids,gate,up,shared_g,shared_u,mid,p0,p1,p2,p3,p4,gid,sg,lane);
}

kernel void moe_gate_up_iq2_v2(
        device const float4 *x             [[buffer(0)]],
        device const uint *ids             [[buffer(1)]],
        device const block_iq2_xs *gate    [[buffer(2)]],
        device const block_iq2_xs *up      [[buffer(3)]],
        device const block_q8_0 *shared_g  [[buffer(4)]],
        device const block_q8_0 *shared_u  [[buffer(5)]],
        device float2 *mid                 [[buffer(6)]],
        device const uchar *p0             [[buffer(7)]],
        device const uchar *p1             [[buffer(8)]],
        device const uchar *p2             [[buffer(9)]],
        device const uchar *p3             [[buffer(10)]],
        device const uchar *p4             [[buffer(11)]],
        device const uchar *p5             [[buffer(12)]],
        device const uchar *p6             [[buffer(13)]],
        device const uchar *p7             [[buffer(14)]],
        device const uchar *p8             [[buffer(15)]],
        device const uchar *p9             [[buffer(16)]],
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
        gate = (device const block_iq2_xs *)iq2_retained_ext(expert - 64, p0,p1,p2,p3,p4,p5,p6,p7,p8,p9);
        up = gate + 4096;
    } else {
        gate += expert * 4096;
        up += expert * 4096;
    }
    float4 acc = 0;
    #pragma clang loop unroll(disable)
    for (uint i = 0; i < 4; ++i) {
        const uint ib = pair * 16 + i * 2 + (lane >> 4);
        float4 a[4];
        #pragma unroll
        for (uint j = 0; j < 4; ++j) a[j] = x[i * 128 + 4 * lane + j];
        acc.x += iq2_xs_16(gate[ib],     lane & 15, a);
        acc.y += iq2_xs_16(up[ib],       lane & 15, a);
        acc.z += iq2_xs_16(gate[ib + 8], lane & 15, a);
        acc.w += iq2_xs_16(up[ib + 8],   lane & 15, a);
    }
    moe_store_gate(acc * 0.25f, mid, lane);
}

template<bool paged>
inline void moe_down_iq2_impl(
        device const float4 *mid, device const uint *ids,
        device const block_iq3_xxs *down, device const block_q8_0 *shared_d,
        device float4 *projected, device const uchar *p0, device const uchar *p1,
        device const uchar *p2, device const uchar *p3, device const uchar *p4,
        uint3 gid, ushort sg, ushort lane) {
    const uint row4 = 2 * gid.x + sg;
    const uint slot = 9 * gid.z + gid.y;
    mid += slot * 128;
    float4 acc;
    if (gid.y == 8) {
        acc = moe_q8_down_rows(mid, shared_d + row4 * 64, lane);
    } else {
        const uint expert = ids[gid.z * 8 + gid.y];
        if (paged && expert >= 64) {
            auto ptr = iq2_retained(expert - 64, p0, p1, p2, p3, p4);
            down = (device const block_iq3_xxs *)(ptr + 8192 * sizeof(block_iq2_xs));
        } else down += expert * 4096;
        // Each half of the SIMD group computes two complete rows, with
        // 16 lanes covering the 512 values in chunks of 32.
        const uint ib = row4 * 8 + (lane >> 4) * 4 + ((lane >> 3) & 1);
        float4 a[8];
        #pragma unroll
        for (uint j = 0; j < 8; ++j) a[j] = mid[(lane & 15) * 8 + j];
        const float2 pair = 0.5f * float2(moe_xxs_32(down[ib], lane & 7, a),
                                         moe_xxs_32(down[ib + 2], lane & 7, a));
        acc = lane < 16 ? float4(pair, 0, 0) : float4(0, 0, pair);
    }
    const float4 value = simd_sum(acc);
    if (lane == 0) projected[slot * 512 + row4] = value;
}

kernel void moe_down_iq2(
        device const float4 *mid            [[buffer(0)]],
        device const uint *ids              [[buffer(1)]],
        device const block_iq3_xxs *down    [[buffer(2)]],
        device const block_q8_0 *shared_d   [[buffer(3)]],
        device float4 *projected            [[buffer(4)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    moe_down_iq2_impl<false>(mid,ids,down,shared_d,projected,
                             nullptr,nullptr,nullptr,nullptr,nullptr,gid,sg,lane);
}

kernel void moe_down_iq2_paged(
        device const float4 *mid            [[buffer(0)]],
        device const uint *ids              [[buffer(1)]],
        device const block_iq3_xxs *down    [[buffer(2)]],
        device const block_q8_0 *shared_d   [[buffer(3)]],
        device float4 *projected            [[buffer(4)]],
        device const uchar *p0              [[buffer(5)]],
        device const uchar *p1              [[buffer(6)]],
        device const uchar *p2              [[buffer(7)]],
        device const uchar *p3              [[buffer(8)]],
        device const uchar *p4              [[buffer(9)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    moe_down_iq2_impl<true>(mid,ids,down,shared_d,projected,p0,p1,p2,p3,p4,gid,sg,lane);
}

kernel void moe_down_iq2_v2(
        device const float4 *mid            [[buffer(0)]],
        device const uint *ids              [[buffer(1)]],
        device const block_iq3_xxs *down    [[buffer(2)]],
        device const block_q8_0 *shared_d   [[buffer(3)]],
        device float4 *projected            [[buffer(4)]],
        device const uchar *p0              [[buffer(5)]],
        device const uchar *p1              [[buffer(6)]],
        device const uchar *p2              [[buffer(7)]],
        device const uchar *p3              [[buffer(8)]],
        device const uchar *p4              [[buffer(9)]],
        device const uchar *p5              [[buffer(10)]],
        device const uchar *p6              [[buffer(11)]],
        device const uchar *p7              [[buffer(12)]],
        device const uchar *p8              [[buffer(13)]],
        device const uchar *p9              [[buffer(14)]],
        constant uint4 &mask                [[buffer(15)]],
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
        if (expert >= 64) {
            auto ptr = iq2_retained_ext(expert - 64, p0,p1,p2,p3,p4,p5,p6,p7,p8,p9);
            down = (device const block_iq3_xxs *)(ptr + 8192 * sizeof(block_iq2_xs));
        } else down += expert * 4096;
        const uint ib = row4 * 8 + (lane >> 4) * 4 + ((lane >> 3) & 1);
        float4 a[8];
        #pragma unroll
        for (uint j = 0; j < 8; ++j) a[j] = mid[(lane & 15) * 8 + j];
        const float2 pair = 0.5f * float2(moe_xxs_32(down[ib], lane & 7, a),
                                         moe_xxs_32(down[ib + 2], lane & 7, a));
        acc = lane < 16 ? float4(pair, 0, 0) : float4(0, 0, pair);
    }
    const float4 value = simd_sum(acc);
    if (lane == 0) projected[slot * 512 + row4] = value;
}

inline void moe_group_gate_up_iq2_core(
        device const float4 *x,
        device const MoEGroupItem &item,
        device const block_iq2_xs *gate,
        device const block_iq2_xs *up,
        device float2 *mid,
        uint pair, ushort lane) {
    x += item.token * 512;
    mid += item.slot * 256 + pair;
    float4 acc = 0;
    #pragma clang loop unroll(disable)
    for (uint i = 0; i < 4; ++i) {
        const uint ib = pair * 16 + i * 2 + (lane >> 4);
        float4 a[4];
        #pragma unroll
        for (uint j = 0; j < 4; ++j) a[j] = x[i * 128 + 4 * lane + j];
        acc.x += iq2_xs_16(gate[ib],     lane & 15, a);
        acc.y += iq2_xs_16(up[ib],       lane & 15, a);
        acc.z += iq2_xs_16(gate[ib + 8], lane & 15, a);
        acc.w += iq2_xs_16(up[ib + 8],   lane & 15, a);
    }
    moe_store_gate(acc * 0.25f, mid, lane);
}

kernel void moe_group_gate_up_iq2(
        device const float4 *x             [[buffer(0)]],
        device const MoEGroupItem *items   [[buffer(1)]],
        device const block_iq2_xs *gate    [[buffer(2)]],
        device const block_iq2_xs *up      [[buffer(3)]],
        device float2 *mid                 [[buffer(4)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    device const MoEGroupItem &item = items[gid.y];
    const uint expert = item.expert;
    moe_group_gate_up_iq2_core(x, item, gate + expert * 4096, up + expert * 4096, mid, gid.x * 2 + sg, lane);
}

kernel void moe_group_gate_up_iq2_v2(
        device const float4 *x             [[buffer(0)]],
        device const MoEGroupItem *items   [[buffer(1)]],
        device const block_iq2_xs *gate    [[buffer(2)]],
        device const block_iq2_xs *up      [[buffer(3)]],
        device float2 *mid                 [[buffer(4)]],
        device const uchar *p0 [[buffer(5)]],  device const uchar *p1 [[buffer(6)]],
        device const uchar *p2 [[buffer(7)]],  device const uchar *p3 [[buffer(8)]],
        device const uchar *p4 [[buffer(9)]],  device const uchar *p5 [[buffer(10)]],
        device const uchar *p6 [[buffer(11)]], device const uchar *p7 [[buffer(12)]],
        device const uchar *p8 [[buffer(13)]], device const uchar *p9 [[buffer(14)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    device const MoEGroupItem &item = items[gid.y];
    const uint expert = item.expert;
    if (expert >= 64) {
        gate = (device const block_iq2_xs *)iq2_retained_ext(expert - 64, p0,p1,p2,p3,p4,p5,p6,p7,p8,p9);
        up = gate + 4096;
    } else {
        gate += expert * 4096;
        up += expert * 4096;
    }
    moe_group_gate_up_iq2_core(x, item, gate, up, mid, gid.x * 2 + sg, lane);
}

inline void moe_group_down_iq2_core(
        device const float4 *mid,
        device const MoEGroupItem &item,
        device const block_iq3_xxs *down,
        device float4 *projected,
        uint row4, ushort lane) {
    mid += item.slot * 128;
    const uint ib = row4 * 8 + (lane >> 4) * 4 + ((lane >> 3) & 1);
    float4 a[8];
    #pragma unroll
    for (uint j = 0; j < 8; ++j) a[j] = mid[(lane & 15) * 8 + j];
    const float2 pair = 0.5f * float2(moe_xxs_32(down[ib], lane & 7, a),
                                      moe_xxs_32(down[ib + 2], lane & 7, a));
    const float4 acc = lane < 16 ? float4(pair, 0, 0) : float4(0, 0, pair);
    const float4 value = simd_sum(acc);
    if (lane == 0) projected[item.slot * 512 + row4] = value;
}

kernel void moe_group_down_iq2(
        device const float4 *mid            [[buffer(0)]],
        device const MoEGroupItem *items    [[buffer(1)]],
        device const block_iq3_xxs *down    [[buffer(2)]],
        device float4 *projected            [[buffer(3)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    device const MoEGroupItem &item = items[gid.y];
    moe_group_down_iq2_core(mid, item, down + item.expert * 4096, projected, 2 * gid.x + sg, lane);
}

kernel void moe_group_down_iq2_v2(
        device const float4 *mid            [[buffer(0)]],
        device const MoEGroupItem *items    [[buffer(1)]],
        device const block_iq3_xxs *down    [[buffer(2)]],
        device float4 *projected            [[buffer(3)]],
        device const uchar *p0 [[buffer(4)]],  device const uchar *p1 [[buffer(5)]],
        device const uchar *p2 [[buffer(6)]],  device const uchar *p3 [[buffer(7)]],
        device const uchar *p4 [[buffer(8)]],  device const uchar *p5 [[buffer(9)]],
        device const uchar *p6 [[buffer(10)]], device const uchar *p7 [[buffer(11)]],
        device const uchar *p8 [[buffer(12)]], device const uchar *p9 [[buffer(13)]],
        uint3 gid [[threadgroup_position_in_grid]],
        ushort sg [[simdgroup_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]]) {
    device const MoEGroupItem &item = items[gid.y];
    const uint expert = item.expert;
    if (expert >= 64) {
        auto ptr = iq2_retained_ext(expert - 64, p0,p1,p2,p3,p4,p5,p6,p7,p8,p9);
        down = (device const block_iq3_xxs *)(ptr + 8192 * sizeof(block_iq2_xs));
    } else {
        down += expert * 4096;
    }
    moe_group_down_iq2_core(mid, item, down, projected, 2 * gid.x + sg, lane);
}
