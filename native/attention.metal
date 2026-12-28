// One sequence. The two dispatch parameters are the first absolute
// position and the number of consecutive tokens (1..8).
// Inputs in a speculative batch are immutable, even when its suffix is rejected.

// 64 * B groups, 32 threads. The convolution history holds raw QKV rows.
kernel void gdn_prep(
        device const float4 * qkvz     [[buffer(0)]],
        device const float  * ba       [[buffer(1)]],
        device const float4 * conv     [[buffer(2)]],
        device const float  * a        [[buffer(3)]],
        device const float  * dt       [[buffer(4)]],
        device       float4 * history  [[buffer(5)]],
        device       float  * scratch  [[buffer(6)]],
        constant uint2 & p             [[buffer(7)]],
        uint group [[threadgroup_position_in_grid]],
        uint lane  [[thread_index_in_threadgroup]]) {
    const uint t = group / 64;
    const uint h = group % 64;
    const uint pos = p.x + t;
    const uint col = 32 * h + lane;
    const float4 x = qkvz[t * 3072 + col];
    history[(pos & 15) * 2048 + col] = x;

    // Read the current dispatch directly instead of waiting for other groups.
    float4 y = 0;
    #pragma unroll
    for (uint i = 0; i < 4; ++i) {
        const uint lag = 3 - i;
        float4 prev = 0;
        if (lag == 0) {
            prev = x;
        } else if (lag <= t) {
            prev = qkvz[(t - lag) * 3072 + col];
        } else if (lag <= pos) {
            prev = history[((pos - lag) & 15) * 2048 + col];
        }
        const uint c = 4 * col;
        const float4 tap = float4(conv[c][i], conv[c+1][i], conv[c+2][i], conv[c+3][i]);
        y += prev * tap;
    }
    y = y / (1.0f + exp(-y));
    if (h < 32) {
        y *= rsqrt(simd_sum(dot(y, y)) + 1e-6f);
    }
    device float * row = scratch + t * 8256;
    ((device float4 *)row)[col] = y;

    // The 32 beta logits precede the 32 time-step logits in the combined matrix.
    if (h == 63) {
        const float alpha = ba[t*64 + 32 + lane] + dt[lane];
        const float e = exp(-abs(alpha));
        const float softplus = max(alpha, 0.0f) + (e < 1e-4f ? e : log(1.0f + e));
        row[8192 + lane] = sigmoid(ba[t*64 + lane]);
        row[8224 + lane] = exp(a[lane] * softplus);
    }
}

// 1024 groups, 128 threads. One SIMD group owns a full output channel's
// 128 state coefficients. p.x is 0 to reset, or 1 + the accepted input
// count to replay from the first checkpoint. The original two-checkpoint
// kernel also accepts 1 to continue directly from the final checkpoint.
template<int mode>
inline void gdn_update(device const float *scratch, device float4 *state, device float *out,
                       uint2 p, device const float *prior, uint group, uint tid) {
    const uint lane = tid & 31;
    const uint channel = group * 4 + tid / 32;
    const uint head = channel / 128;
    // Q/K heads repeat in two banks of 16. They are not interleaved pairs.
    const uint qcol = (head & 15) * 32 + lane;
    const uint cell = channel * 32 + lane;
    float4 s = p.x == 0 ? float4(0.0f) : state[(mode == 0 && p.x > 1 ? 131072u : 0u) + cell];
    int first = min(0, 2 - int(p.x));
    for (int step = first; step < int(p.y); ++step) {
        device const float * row = step < 0 ? prior + (step-first+1)*8256 : scratch + step*8256;
        device const float4 * qk = (device const float4 *)row;
        const float4 k = qk[512 + qcol];
        const float4 q = qk[qcol];
        s *= row[8224 + head];
        const float prediction = simd_sum(dot(s, k));
        s += k * ((row[4096 + channel] - prediction) * row[8192 + head]);
        if (step < 0) continue;
        const uint t = uint(step);
        if (mode == 1) {
            if (t == 0) state[cell] = s;
        } else if (mode == 2) {
            if (t + 1 == p.y) state[cell] = s;
        } else {
            if (t == 0 && p.y > 1) state[131072 + cell] = s;
            if (t+1 == p.y) state[cell] = s;
        }
        const float result = simd_sum(dot(s, q));
        if (lane == 0) {
            out[t * 4096 + channel] = result * 0.08838834764831845f;
        }
    }
}

kernel void gdn_step(
        device const float  * scratch [[buffer(0)]],
        device       float4 * state   [[buffer(1)]],
        device       float  * out     [[buffer(2)]],
        constant uint2 & p            [[buffer(3)]],
        device const float * prior   [[buffer(4)]],
        uint group [[threadgroup_position_in_grid]],
        uint tid   [[thread_index_in_threadgroup]]) {
    gdn_update<0>(scratch,state,out,p,prior,group,tid);
}

// One state per layer. Store the always-accepted first row. Before the
// next batch, replay rows 1..accepted-1 from the preceding scratch bank.
// p.x is zero for reset and 1 + accepted thereafter, even on a full hit.
kernel void gdn_step_single(
        device const float  * scratch [[buffer(0)]],
        device       float4 * state   [[buffer(1)]],
        device       float  * out     [[buffer(2)]],
        constant uint2 & p            [[buffer(3)]],
        device const float * prior   [[buffer(4)]],
        uint group [[threadgroup_position_in_grid]],
        uint tid   [[thread_index_in_threadgroup]]) {
    gdn_update<1>(scratch,state,out,p,prior,group,tid);
}

// Non-speculative prefill: store the final row's state so consecutive
// prefill tiles continue directly with zero replay.
kernel void gdn_step_prefill(
        device const float  * scratch [[buffer(0)]],
        device       float4 * state   [[buffer(1)]],
        device       float  * out     [[buffer(2)]],
        constant uint2 & p            [[buffer(3)]],
        device const float * prior   [[buffer(4)]],
        uint group [[threadgroup_position_in_grid]],
        uint tid   [[thread_index_in_threadgroup]]) {
    gdn_update<2>(scratch,state,out,p,prior,group,tid);
}

// 32 * B groups, 32 threads. The output gate uses sigmoid in Qwen4.
kernel void gdn_gate(
        device       float4 * out     [[buffer(0)]],
        device const float4 * qkvz    [[buffer(1)]],
        device const float4 * norm    [[buffer(2)]],
        constant uint2 & p            [[buffer(3)]],
        uint group [[threadgroup_position_in_grid]],
        uint lane  [[thread_index_in_threadgroup]]) {
    const uint i = group * 32 + lane;
    const float4 x = out[i];
    const float4 z = qkvz[(group / 32 + 1) * 2048 + i];
    const float scale = rsqrt(simd_sum(dot(x, x)) / 128.0f + 1e-6f);
    out[i] = x * scale * norm[lane] / (1.0f + exp(-z));
}

// 18 * B groups, 32 threads. The first 2 * B groups populate K/V,
// so MTP catch-up can dispatch just those groups with no query projection.
template<bool Vision>
inline void attn_prep_impl(
        device float * qgate, device const float * k, device const float * v,
        device const float * qnorm, device const float * knorm,
        device half * kcache, device half * vcache, uint2 p,
        device const uint4 * coords, uint group, uint lane) {
    const bool kv = group < 2 * p.y;
    const uint row = kv ? group : group - 2 * p.y;
    const uint pos = p.x + (kv ? row / 2 : row / 16);
    const uint offset = row * (kv ? 256 : 512) + lane;
    const uint cache = p.x * 512 + group * 256 + lane;
    device const float * src = kv ? k : qgate;
    device const float * norm = kv ? knorm : qnorm;

    float x[8];
    float ss = 0.0f;
    #pragma unroll
    for (uint j = 0; j < 8; ++j) {
        x[j] = src[offset + 32*j];
        ss += x[j] * x[j];
    }
    const float scale = rsqrt(simd_sum(ss) / 256.0f + 1e-6f);
    #pragma unroll
    for (uint j = 0; j < 8; ++j) {
        x[j] *= scale * norm[lane + 32*j];
    }
    // The 32 pairs (i, i+32) interleave [11 time, 11 height, 10 width].
    // Only rotation uses visual coordinates. K/V storage stays sequential.
    const uint rotary = Vision ? coords[pos][lane % 3] : pos;
    const float angle = float(rotary) * pow(10000000.0f, -float(lane) / 32.0f);
    const float c = cos(angle);
    const float s = sin(angle);
    const float x0 = x[0];
    x[0] = c*x0 - s*x[1];
    x[1] = s*x0 + c*x[1];
    #pragma unroll
    for (uint j = 0; j < 8; ++j) {
        if (kv) {
            kcache[cache + 32*j] = half(x[j]);
            vcache[cache + 32*j] = half(v[offset + 32*j]);
        } else {
            qgate[offset + 32*j] = x[j];
        }
    }
}

kernel void attn_prep(
        device       float * qgate    [[buffer(0)]],
        device const float * k        [[buffer(1)]],
        device const float * v        [[buffer(2)]],
        device const float * qnorm    [[buffer(3)]],
        device const float * knorm    [[buffer(4)]],
        device       half  * kcache   [[buffer(5)]],
        device       half  * vcache   [[buffer(6)]],
        constant uint2 & p            [[buffer(7)]],
        uint group [[threadgroup_position_in_grid]],
        uint lane  [[thread_index_in_threadgroup]]) {
    attn_prep_impl<false>(qgate, k, v, qnorm, knorm, kcache, vcache, p, nullptr, group, lane);
}

kernel void attn_prep_vision(
        device       float * qgate    [[buffer(0)]],
        device const float * k        [[buffer(1)]],
        device const float * v        [[buffer(2)]],
        device const float * qnorm    [[buffer(3)]],
        device const float * knorm    [[buffer(4)]],
        device       half  * kcache   [[buffer(5)]],
        device       half  * vcache   [[buffer(6)]],
        constant uint2 & p            [[buffer(7)]],
        device const uint4 * coords   [[buffer(8)]],
        uint group [[threadgroup_position_in_grid]],
        uint lane  [[thread_index_in_threadgroup]]) {
    attn_prep_impl<true>(qgate, k, v, qnorm, knorm, kcache, vcache, p, coords, group, lane);
}

// 16 * B groups, 256 threads. Each group computes one 256-wide query head.
// The QSA list holds up to 512 complete blocks of 4 and the unfinished tail.
kernel void attn_step(
        device const float4 * qgate   [[buffer(0)]],
        device const half4  * kcache  [[buffer(1)]],
        device const half4  * vcache  [[buffer(2)]],
        device       float4 * out     [[buffer(3)]],
        device const uint   * selected [[buffer(4)]],
        constant uint2 & p            [[buffer(5)]],
        uint group [[threadgroup_position_in_grid]],
        uint tid   [[thread_index_in_threadgroup]]) {
    const uint t = group / 16;
    const uint n = p.x + t + 1;
    const bool sparse = n > 2051;
    const uint count = sparse ? 2048 + (n & 3) : n;
    const uint base = ((group & 15) / 8) * 64;
    const uint sg = tid / 32;
    const uint lane = tid & 31;
    const float4 qa = qgate[group * 128 + lane];
    const float4 qb = qgate[group * 128 + lane + 32];

    threadgroup float score[2052];
    threadgroup float reduce[8];
    threadgroup float4 partial[512];
    float m = -3.402823466e38f;
    for (uint i = sg; i < count; i += 8) {
        const uint pos = sparse ? selected[t*2052 + i] : i;
        const uint off = pos*128 + base + lane;
        const float a = dot(qa, float4(kcache[off]));
        const float b = dot(qb, float4(kcache[off+32]));
        const float z = simd_sum(a + b) * 0.0625f;
        m = max(m, z);
        if (lane == 0) {
            score[i] = z;
        }
    }
    if (lane == 0) {
        reduce[sg] = m;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    m = simd_max(reduce[lane & 7]);
    float sum = 0.0f;
    for (uint i = tid; i < count; i += 256) {
        const float w = exp(score[i] - m);
        score[i] = w;
        sum += w;
    }
    sum = simd_sum(sum);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (lane == 0) {
        reduce[sg] = sum;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float4 va = 0;
    float4 vb = 0;
    for (uint i = sg; i < count; i += 8) {
        const uint pos = sparse ? selected[t*2052 + i] : i;
        const uint off = pos*128 + base + lane;
        const float w = score[i];
        va += w * float4(vcache[off]);
        vb += w * float4(vcache[off+32]);
    }
    partial[sg*64 + lane] = va;
    partial[sg*64 + lane + 32] = vb;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (tid < 64) {
        const float denom = simd_sum(lane < 8 ? reduce[lane] : 0.0f);
        float4 y = 0;
        #pragma unroll
        for (uint i = 0; i < 8; ++i) {
            y += partial[i*64 + tid];
        }
        const float4 gate = qgate[group * 128 + 64 + tid];
        out[group * 64 + tid] = y / denom / (1.0f + exp(-gate));
    }
}
