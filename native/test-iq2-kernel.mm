// From the project root, build and run independently of any existing app:
// clang++ -std=c++17 -O2 -Wall -Wextra -fobjc-arc -framework Metal -framework Foundation native/test-iq2-kernel.mm -o /tmp/qwen-test-iq2
// /tmp/qwen-test-iq2
// Only reads selected matrices from block 0 of the local IQ2 core.
#import <Metal/Metal.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <stdexcept>
#include <string>

// The test uses ggml's original scalar lookup tables independently of Metal.
#define GGML_COMMON_IMPL_CPP
#include "../llama.cpp/ggml/src/ggml-common.h"

namespace {
using Byte = unsigned char;
using Buf = id<MTLBuffer>;
using std::runtime_error;
constexpr unsigned batch = 3, routes = 8, ranks = routes + 1;
constexpr unsigned gateBytes = 4096 * 74, downBytes = 4096 * 98, q8Bytes = 32768 * 34;
constexpr unsigned slotBytes = 2 * gateBytes + downBytes;

float fp16(const Byte *p) {
    __fp16 v;
    memcpy(&v, p, sizeof(v));
    return v;
}

// Decode individual groups in row order using ggml's IQ2_XS / IQ3_XXS
// definitions (ggml-quants.c). Accumulate signed scalar products in double.
double rowDot(const float *x, const Byte *weights, unsigned width, bool shared) {
    double sum = 0;
    if (shared) {
        for (unsigned i = 0; i < width; i += 32, weights += 34) {
            const float d = fp16(weights);
            for (unsigned j = 0; j < 32; ++j)
                sum += double(x[i + j]) * d * int8_t(weights[j + 2]);
        }
    } else if (width == 2048) {
        for (unsigned i = 0; i < width; i += 256, weights += 74) {
            for (unsigned g = 0; g < 32; ++g) {
                uint16_t index;
                memcpy(&index, weights + 2 + g * 2, sizeof(index));
                const unsigned scale = (weights[66 + g/4] >> (g % 4 < 2 ? 0 : 4)) & 15;
                const double d = fp16(weights) * (scale + 0.5) * 0.25;
                const auto signs = ksigns_iq2xs[index >> 9];
                const auto grid = (const Byte *)&iq2xs_grid[index & 511];
                for (unsigned j = 0; j < 8; ++j)
                    sum += x[i + 8*g + j] * d * grid[j] * (signs & (1 << j) ? -1 : 1);
            }
        }
    } else {
        for (unsigned i = 0; i < width; i += 256, weights += 98) {
            for (unsigned g = 0; g < 8; ++g) {
                uint32_t meta;
                memcpy(&meta, weights + 66 + g * 4, sizeof(meta));
                const double d = fp16(weights) * ((meta >> 28) + 0.5) * 0.5;
                for (unsigned j = 0; j < 32; ++j) {
                    const auto signs = ksigns_iq2xs[(meta >> (7 * (j/8))) & 127];
                    const auto grid = (const Byte *)&iq3xxs_grid[weights[2 + 8*g + j/4]];
                    sum += x[i + 32*g + j] * d * grid[j%4] * (signs & (1 << (j%8)) ? -1 : 1);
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
            throw runtime_error("IQ2 result mismatch");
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
    for (NSString *part in @[@"iq-tables", @"ops", @"moe", @"moe-q4", @"moe-iq2"]) {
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
        bank[b] = allocate((limits[b+1] - limits[b]) * slotBytes);
    // Layer-0 gate, up, down offsets of the core produced by make-iq2.sh.
    std::ifstream core("models/Qwen4-35B-A3B-experts-IQ2XS-IQ3XXS-core.gguf", std::ios::binary);
    constexpr size_t exps[] = {1230727936, 1311542016, 1126853376};
    constexpr size_t shexp[] = {1310427904, 1389136640, 1229613824};
    // Input table is kept separate from the Metal bank indexing for verification.
    Byte *table[19][3];
    for (unsigned p = 0; p < 3; ++p) {
        shared[p] = allocate(q8Bytes);
        table[18][p] = static_cast<Byte *>(shared[p].contents);
        core.seekg(shexp[p]).read((char *)table[18][p], q8Bytes);
        const unsigned bytes = p == 2 ? downBytes : gateBytes;
        scratch[p] = allocate(2 * bytes);
        for (unsigned id = 0; id < 2; ++id)
            table[id][p] = static_cast<Byte *>(scratch[p].contents) + id * bytes;
        for (unsigned b = 0; b < 5; ++b)
            for (unsigned j = limits[b]; j < limits[b+1]; ++j)
                table[2+j][p] = static_cast<Byte *>(bank[b].contents) + (j - limits[b]) * slotBytes + p * gateBytes;
        direct[p] = allocate(256 * bytes, false);
        for (unsigned id = 0; id < 18; ++id) {
            const size_t offset = experts[id] * bytes;
            core.seekg(exps[p] + offset).read((char *)table[id][p], bytes);
            memcpy(static_cast<Byte *>(direct[p].contents) + offset, table[id][p], bytes);
        }
        if (!core) throw runtime_error("Could not read layer-0 IQ2 matrices");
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
    run(@"moe_gate_up_iq2", 128, {x, directIDs, direct[0], direct[1], shared[0], shared[1], directMid}, false);
    run(@"moe_down_iq2", 256, {directMid, directIDs, direct[2], shared[2], directOut}, false);
    run(@"moe_gate_up_iq2_paged", 128, {x, ids, scratch[0], scratch[1], shared[0], shared[1], mid}, true);
    run(@"moe_down_iq2_paged", 256, {mid, ids, scratch[2], shared[2], out}, true);
    [enc endEncoding];
    [cmd commit];
    [cmd waitUntilCompleted];
    if (cmd.status != MTLCommandBufferStatusCompleted) throw runtime_error(cmd.error.localizedDescription.UTF8String);
    if (memcmp(mid.contents, directMid.contents, mid.length) || memcmp(out.contents, directOut.contents, out.length))
        throw runtime_error("Direct and paged IQ2 kernels disagree");
    printf("Direct and paged IQ2 results are bit-identical through expert 255.\n");

    Check gate{"gate/up"}, down{"down"};
    for (unsigned slot = 0; slot < batch * ranks; ++slot) {
        const unsigned t = slot / ranks, rank = slot % ranks;
        const bool isShared = rank == routes;
        const unsigned id = isShared ? 18 : ((t * routes + rank) * 7) % 18;
        const unsigned inputStride = (isShared ? q8Bytes : gateBytes) / 512;
        const unsigned outputStride = (isShared ? q8Bytes : downBytes) / 2048;
        const float *a = (float *)x.contents + 2048 * t;
        float hidden[512];
        for (unsigned j = 0; j < 512; ++j) {
            const unsigned off = j * inputStride;
            const double g = rowDot(a, table[id][0] + off, 2048, isShared);
            const double u = rowDot(a, table[id][1] + off, 2048, isShared);
            hidden[j] = g * u / (1 + std::exp(-g));
            gate.compare(((float *)mid.contents)[slot * 512 + j], hidden[j]);
        }
        for (unsigned j = 0; j < 2048; ++j) {
            const unsigned off = j * outputStride;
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
