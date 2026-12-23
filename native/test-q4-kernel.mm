// From the project root, build and run independently of any existing app:
// clang++ -std=c++17 -O2 -Wall -Wextra -fobjc-arc -framework Metal -framework Foundation native/test-q4-kernel.mm -o /tmp/qwen-test-q4
// /tmp/qwen-test-q4
// Only reads selected matrices from block 0 of the original Q4_K_M shards.
#import <Metal/Metal.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <stdexcept>
#include <string>

namespace {
using Byte = unsigned char;
using Buf = id<MTLBuffer>;
using std::runtime_error;
constexpr unsigned batch = 3, routes = 8, ranks = routes + 1;
constexpr unsigned q4Bytes = 4096 * 144, q8Bytes = 32768 * 34;

float fp16(const Byte *p) {
    __fp16 v;
    memcpy(&v, p, sizeof(v));
    return v;
}

// Scalar decoder in logical row order. Accumulate in double precision, without
// the shader's vectorized scale extraction, nibble pairing or precomputed sums.
double rowDot(const float *x, const Byte *weights, unsigned width, bool shared) {
    double sum = 0;
    if (shared) {
        for (unsigned i = 0; i < width; i += 32, weights += 34) {
            const float d = fp16(weights);
            for (unsigned j = 0; j < 32; ++j)
                sum += double(x[i + j]) * d * int8_t(weights[j + 2]);
        }
    } else {
        for (unsigned i = 0; i < width; i += 256, weights += 144) {
            const Byte *sc = weights + 4;
            for (unsigned g = 0; g < 8; ++g) {
                const int scale = g < 4 ? sc[g] & 63 : (sc[g + 4] & 15) + (sc[g - 4] >> 6) * 16;
                const int min = g < 4 ? sc[g + 4] & 63 : (sc[g + 4] >> 4) + (sc[g] >> 6) * 16;
                const float d = fp16(weights) * scale, m = fp16(weights + 2) * min;
                for (unsigned j = 0; j < 32; ++j) {
                    const int packed = weights[16 + 32 * (g / 2) + j];
                    const int q = g % 2 ? packed >> 4 : packed & 15;
                    sum += double(x[i + g * 32 + j]) * (d * q - m);
                }
            }
        }
    }
    return sum;
}

struct Check {
    const char *name;
    unsigned count = 0;
    double maxError = 0;
    void compare(double value, double ref) {
        const double error = std::abs(value - ref);
        if (!(error <= 3e-5 * (1 + std::abs(ref)))) {
            fprintf(stderr, "%s at %u: Metal %.10g, CPU %.10g\n", name, count, value, ref);
            throw runtime_error("Q4_K result mismatch");
        }
        maxError = std::max(maxError, error);
        ++count;
    }
};

void test() {
    auto gpu = MTLCreateSystemDefaultDevice();
    if (!gpu) throw runtime_error("Metal unavailable");
    NSError *err = nil;
    auto source = [NSMutableString stringWithString:@"#include <metal_stdlib>\nusing namespace metal;\n"];
    for (NSString *part in @[@"iq-tables", @"ops", @"moe", @"moe-q4"]) {
        auto path = [NSString stringWithFormat:@"native/%@.metal", part];
        auto text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&err];
        if (!text) throw runtime_error(err.localizedDescription.UTF8String);
        [source appendFormat:@"%@\n", text];
    }
    auto lib = [gpu newLibraryWithSource:source options:nil error:&err];
    if (!lib) throw runtime_error(err.localizedDescription.UTF8String);
    auto allocate = [&](unsigned size, bool poison = true) {
        auto b = [gpu newBufferWithLength:size options:MTLResourceStorageModeShared];
        if (!b) throw runtime_error("Metal buffer unavailable");
        if (poison) memset(b.contents, 0xff, size);
        return b;
    };
    auto x = allocate(batch * 2048 * 4), ids = allocate(batch * routes * 4);
    auto mid = allocate(batch * ranks * 512 * 4), out = allocate(batch * ranks * 2048 * 4);
    auto directIDs = allocate(ids.length), directMid = allocate(mid.length), directOut = allocate(out.length);
    Buf scratch[3], shared[3], bank[5], direct[3];
    // Cover the boundary between scratch and retained slots and the last GGUF expert.
    constexpr unsigned experts[18] = {0,1,2,3,31,32,62,63,64,65,79,80,90,135,142,224,254,255};
    const unsigned limits[] = {0, 4, 8, 11, 12, 16};
    for (unsigned b = 0; b < 5; ++b)
        bank[b] = allocate((limits[b+1] - limits[b]) * 3 * q4Bytes);
    // Layer-0 gate, up, down offsets include their respective GGUF headers.
    std::ifstream routed("models/Qwen4-35B-A3B-Q4_K_M-00002-of-00003.gguf", std::ios::binary);
    std::ifstream dense("models/Qwen4-35B-A3B-Q4_K_M-00003-of-00003.gguf", std::ios::binary);
    constexpr size_t exps[] = {41536, 151036480, 11822289472};
    constexpr size_t shexp[] = {3028638624, 3029752736, 3027524512};
    // Input table is kept separate from the Metal bank indexing for verification.
    Byte *table[19][3];
    for (unsigned p = 0; p < 3; ++p) {
        shared[p] = allocate(q8Bytes);
        table[18][p] = static_cast<Byte *>(shared[p].contents);
        dense.seekg(shexp[p]).read((char *)table[18][p], q8Bytes);
        scratch[p] = allocate(2 * q4Bytes);
        for (unsigned id = 0; id < 2; ++id)
            table[id][p] = static_cast<Byte *>(scratch[p].contents) + id * q4Bytes;
        for (unsigned b = 0; b < 5; ++b)
            for (unsigned j = limits[b]; j < limits[b+1]; ++j)
                table[2+j][p] = static_cast<Byte *>(bank[b].contents) + (3*(j-limits[b]) + p) * q4Bytes;
        direct[p] = allocate(256 * q4Bytes, false);
        for (unsigned id = 0; id < 18; ++id) {
            const size_t offset = experts[id] * q4Bytes;
            routed.seekg(exps[p] + offset).read((char *)table[id][p], q4Bytes);
            memcpy(static_cast<Byte *>(direct[p].contents) + offset, table[id][p], q4Bytes);
        }
        if (!routed || !dense) throw runtime_error("Could not read layer-0 Q4_K_M matrices");
    }
    for (unsigned i = 0; i < batch * 2048; ++i)
        ((float *)x.contents)[i] = std::sin(i * 3.47) + .5 * std::cos(i * .012);
    for (unsigned i = 0; i < batch * routes; ++i) {
        unsigned id = (i * 7) % 18;
        ((unsigned *)ids.contents)[i] = id < 2 ? id : 64 + id - 2;
        ((unsigned *)directIDs.contents)[i] = experts[id];
    }
    auto queue = [gpu newCommandQueue];
    auto cmd = [queue commandBuffer];
    auto enc = [cmd computeCommandEncoder];
    auto run = [&](NSString *name, unsigned groups, std::initializer_list<Buf> args, bool paged) {
        auto fn = [lib newFunctionWithName:name];
        auto pipe = [gpu newComputePipelineStateWithFunction:fn error:&err];
        if (!pipe) throw runtime_error(err.localizedDescription.UTF8String);
        [enc setComputePipelineState:pipe];
        unsigned index = 0;
        for (auto arg : args) [enc setBuffer:arg offset:0 atIndex:index++];
        if (paged) for (auto b : bank) [enc setBuffer:b offset:0 atIndex:index++];
        [enc dispatchThreadgroups:MTLSizeMake(groups, ranks, batch) threadsPerThreadgroup:MTLSizeMake(64,1,1)];
    };
    run(@"moe_gate_up_q4", 128, {x, directIDs, direct[0], direct[1], shared[0], shared[1], directMid}, false);
    run(@"moe_down_q4", 256, {directMid, directIDs, direct[2], shared[2], directOut}, false);
    run(@"moe_gate_up_q4_paged", 128, {x, ids, scratch[0], scratch[1], shared[0], shared[1], mid}, true);
    run(@"moe_down_q4_paged", 256, {mid, ids, scratch[2], shared[2], out}, true);
    [enc endEncoding];
    [cmd commit];
    [cmd waitUntilCompleted];
    if (cmd.status != MTLCommandBufferStatusCompleted) throw runtime_error(cmd.error.localizedDescription.UTF8String);
    if (memcmp(mid.contents, directMid.contents, mid.length) || memcmp(out.contents, directOut.contents, out.length))
        throw runtime_error("Direct and paged Q4_K kernels disagree");
    printf("Direct and paged Q4_K results are bit-identical through expert 255.\n");

    Check gate{"gate/up"}, down{"down"};
    for (unsigned slot = 0; slot < batch * ranks; ++slot) {
        const unsigned t = slot / ranks, rank = slot % ranks;
        const bool isShared = rank == routes;
        const unsigned id = isShared ? 18 : ((t * routes + rank) * 7) % 18;
        const unsigned bytes = isShared ? q8Bytes : q4Bytes;
        const float *a = (float *)x.contents + 2048 * t;
        float hidden[512];
        for (unsigned j = 0; j < 512; ++j) {
            const unsigned off = j * (bytes / 512);
            const double g = rowDot(a, table[id][0] + off, 2048, isShared);
            const double u = rowDot(a, table[id][1] + off, 2048, isShared);
            hidden[j] = g * u / (1 + std::exp(-g));
            gate.compare(((float *)mid.contents)[slot * 512 + j], hidden[j]);
        }
        for (unsigned j = 0; j < 2048; ++j) {
            const unsigned off = j * (bytes / 2048);
            const double ref = rowDot(hidden, table[id][2] + off, 512, isShared);
            down.compare(((float *)out.contents)[slot * 2048 + j], ref);
        }
    }
    for (const auto &c : {gate, down})
        printf("%s: %u values passed, max absolute error %.8g\n", c.name, c.count, c.maxError);
}
}

int main() {
    @autoreleasepool {
        try { test(); }
        catch (const std::exception &e) { fprintf(stderr, "%s\n", e.what()); return 1; }
    }
}
