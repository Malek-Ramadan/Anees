// Qwen4 sparse attention. Positions are zero-based within a single sequence.
// The K projection writes directly into rawK[pos...pos+B). Each completed
// four-token block updates its own cached key, including after a rollback.
// Dispatch B groups of 160 threads, even before sparse attention is active.
template<bool Vision, bool Ring=false>
inline void qsa_prepare_impl(
        device const float * rawK, device float * idxQ,
        device const float * knorm, device const float * qnorm,
        device half * pooled, uint pos, device const uint4 * coords, uint t, uint tid) {
    const uint h = tid / 32;
    const uint lane = tid & 31;
    const uint n = pos + t + 1;
    const bool key = h == 4;
    if (key ? ((n & 3) != 0) : (n <= 2051)) return;
    const uint at = key ? n - 4 : n - 1;
    // A completed pool starts in the same contiguous view as its last
    // member. A 32-row boundary is also a four-token pool boundary.
    const uint rawAt = Ring ? (pos & 31u) + t - 3 : at;
    const uint base = key ? rawAt * 128 : (4 * t + h) * 128;
    float4 x;
    #pragma unroll
    for (uint i = 0; i < 4; ++i) {
        const uint col = base + lane + i * 32;
        if (key) {
            // The reference stores the raw projected keys at KV-cache precision.
            float sum = 0;
            #pragma unroll
            for (uint j = 0; j < 4; ++j) sum += float(half(rawK[col + j * 128]));
            x[i] = sum * 0.25f;
        } else {
            x[i] = idxQ[col];
        }
    }
    x *= rsqrt(simd_sum(dot(x, x)) / 128.0f + 1e-6f);
    #pragma unroll
    for (uint i = 0; i < 4; ++i) {
        const uint col = lane + i * 32;
        x[i] *= key ? knorm[col] : qnorm[col];
    }
    // A pool uses its first member's coordinates even across an image boundary.
    // Queries use their own coordinates. Both use the same [11,11,10] IMRoPE.
    const uint rotary = Vision ? coords[at][lane % 3] : at;
    const float angle = float(rotary) * pow(10000000.0f, -float(lane) / 32.0f);
    const float c = cos(angle), s = sin(angle);
    x.xy = float2(c * x.x - s * x.y, s * x.x + c * x.y);
    #pragma unroll
    for (uint i = 0; i < 4; ++i) {
        const uint col = lane + i * 32;
        if (key) pooled[(at / 4) * 128 + col] = half(x[i]);
        else idxQ[base + col] = x[i];
    }
}

kernel void qsa_prepare(
        device const float * rawK   [[buffer(0)]],
        device       float * idxQ   [[buffer(1)]],
        device const float * knorm  [[buffer(2)]],
        device const float * qnorm  [[buffer(3)]],
        device        half * pooled [[buffer(4)]],
        constant uint & pos         [[buffer(5)]],
        uint t   [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]]) {
    qsa_prepare_impl<false>(rawK, idxQ, knorm, qnorm, pooled, pos, nullptr, t, tid);
}

kernel void qsa_prepare_vision(
        device const float * rawK   [[buffer(0)]],
        device       float * idxQ   [[buffer(1)]],
        device const float * knorm  [[buffer(2)]],
        device const float * qnorm  [[buffer(3)]],
        device        half * pooled [[buffer(4)]],
        constant uint & pos         [[buffer(5)]],
        device const uint4 * coords [[buffer(6)]],
        uint t   [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]]) {
    qsa_prepare_impl<true>(rawK, idxQ, knorm, qnorm, pooled, pos, coords, t, tid);
}

// Only the new entry points use the 32-row raw key ring. The projection
// writes at (pos % 32) and may spill into up to seven contiguous tail rows.
// Mirror those rows for future batches, including partial acceptance. For
// a crossing batch (B<=8) all current pool reads are at rows 24..38, so
// writes to rows 0..6 are disjoint and need no cross-group synchronization.
inline void qsa_mirror_tail(device float * rawK, uint pos, uint t, uint tid) {
    const uint row = (pos & 31u) + t;
    if (row >= 32 && tid < 128)
        rawK[(row - 32) * 128 + tid] = rawK[row * 128 + tid];
}

kernel void qsa_prepare_ring(
        device       float * rawK   [[buffer(0)]],
        device       float * idxQ   [[buffer(1)]],
        device const float * knorm  [[buffer(2)]],
        device const float * qnorm  [[buffer(3)]],
        device        half * pooled [[buffer(4)]],
        constant uint & pos         [[buffer(5)]],
        uint t   [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]]) {
    qsa_mirror_tail(rawK, pos, t, tid);
    qsa_prepare_impl<false,true>(rawK, idxQ, knorm, qnorm, pooled, pos, nullptr, t, tid);
}

kernel void qsa_prepare_ring_vision(
        device       float * rawK   [[buffer(0)]],
        device       float * idxQ   [[buffer(1)]],
        device const float * knorm  [[buffer(2)]],
        device const float * qnorm  [[buffer(3)]],
        device        half * pooled [[buffer(4)]],
        constant uint & pos         [[buffer(5)]],
        device const uint4 * coords [[buffer(6)]],
        uint t   [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]]) {
    qsa_mirror_tail(rawK, pos, t, tid);
    qsa_prepare_impl<true,true>(rawK, idxQ, knorm, qnorm, pooled, pos, coords, t, tid);
}

// Dispatch ceil((pos+B)/32) by B groups of 256 threads. Each SIMD group
// computes a score for one completed, causally visible block.
kernel void qsa_score(
        device const half4  * pooled [[buffer(0)]],
        device const float4 * idxQ   [[buffer(1)]],
        device       float  * scores [[buffer(2)]],
        constant uint & pos          [[buffer(3)]],
        uint2 group [[threadgroup_position_in_grid]],
        uint tid    [[thread_index_in_threadgroup]]) {
    const uint n = pos + group.y + 1;
    const uint block = group.x * 8 + tid / 32;
    if (n <= 2051 || block >= n / 4) return;
    const uint lane = tid & 31;
    const float4 k = float4(pooled[block * 32 + lane]);
    float score = 0.0f;
    #pragma unroll
    for (uint h = 0; h < 4; ++h) {
        const float4 q = float4(half4(idxQ[(group.y * 4 + h) * 32 + lane]));
        score += max(0.0f, simd_sum(dot(q, k)));
    }
    if (lane == 0) scores[group.y * 8192 + block] = score * 0.08838834764831845f;
}

inline uint qsa_prefix(uint value, uint tid, threadgroup uint * totals) {
    const uint sg = tid / 32;
    const uint sum = simd_sum(value);
    uint offset = simd_prefix_exclusive_sum(value);
    if ((tid & 31) == 0) totals[sg] = sum;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint i = 0; i < sg; ++i) offset += totals[i];
    return offset;
}

// Dispatch B groups of 256 threads. Four radix passes find the exact 512th
// largest nonnegative float. Break ties by earlier block, emit in time order.
kernel void qsa_select(
        device const float * scores  [[buffer(0)]],
        device       uint * selected [[buffer(1)]],
        constant uint & pos          [[buffer(2)]],
        uint t   [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]]) {
    const uint n = pos + t + 1;
    if (n <= 2051) return;
    const uint blocks = n / 4;
    const device float * row = scores + t * 8192;
    device uint * dst = selected + t * 2052;
    threadgroup atomic_uint histogram[256];
    threadgroup uint totals[8];
    threadgroup uint2 cutoff;
    uint threshold = 0, mask = 0, rank = 511;
    for (int shift = 24; shift >= 0; shift -= 8) {
        atomic_store_explicit(histogram + tid, 0u, memory_order_relaxed);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint i = tid; i < blocks; i += 256) {
            const uint bits = as_type<uint>(row[i]);
            if ((bits & mask) == threshold) {
                const uint digit = (bits >> shift) & 255;
                atomic_fetch_add_explicit(histogram + (255 - digit), 1u, memory_order_relaxed);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        const uint count = atomic_load_explicit(histogram + tid, memory_order_relaxed);
        const uint before = qsa_prefix(count, tid, totals);
        if (before <= rank && rank < before + count) {
            cutoff = uint2(threshold | ((255u - tid) << shift), rank - before);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        threshold = cutoff.x;
        rank = cutoff.y;
        mask |= 255u << shift;
    }

    // Each thread owns at most 32 consecutive blocks. The two prefix counts
    // fit independently in 16 bits for contexts up to 32768 tokens.
    const uint span = (blocks + 255) / 256;
    const uint begin = tid * span;
    uint better = 0, equal = 0;
    for (uint i = 0; i < span && begin + i < blocks; ++i) {
        const uint bits = as_type<uint>(row[begin + i]);
        if (bits > threshold) better |= 1u << i;
        if (bits == threshold) equal |= 1u << i;
    }
    const uint before = qsa_prefix(popcount(better) + (popcount(equal) << 16), tid, totals);
    const uint priorTies = min(before >> 16, rank + 1);
    uint write = (before & 65535u) + priorTies;
    uint ties = rank + 1 - priorTies;
    while (ties && equal) {
        better |= equal & (0u - equal);
        equal &= equal - 1;
        --ties;
    }
    while (better) {
        const uint first = (begin + ctz(better)) * 4;
        ((device uint4 *) dst)[write++] = first + uint4(0, 1, 2, 3);
        better &= better - 1;
    }
    if (tid < (n & 3)) dst[2048 + tid] = blocks * 4 + tid;
}
