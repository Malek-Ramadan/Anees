// Build an optional Q4_0 dense-weight shard for the local Qwen4 IQ3 core.
// Usage: qwen4-dense IQ3_CORE.gguf IMATRIX.gguf NEW_OVERLAY.gguf
#include "gguf.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <future>
#include <memory>
#include <stdexcept>
#include <string>
#include <unistd.h>
#include <vector>

using Gguf = std::unique_ptr<gguf_context, decltype(&gguf_free)>;

struct Input {
    std::unique_ptr<FILE, decltype(&fclose)> file;
    ggml_context * tensors = nullptr;
    Gguf meta;

    explicit Input(const char * path)
        : file(fopen(path, "rb"), fclose),
          meta(file ? gguf_init_from_file_ptr(file.get(), {true, &tensors}) : nullptr, gguf_free) {
        if (!meta) throw std::runtime_error(std::string("Cannot read GGUF ") + path);
    }
    ~Input() { ggml_free(tensors); }

    void read(int64_t id, void * data, size_t bytes, size_t start = 0) const {
        const size_t offset = gguf_get_data_offset(meta.get()) + gguf_get_tensor_offset(meta.get(), id);
        if (pread(fileno(file.get()), data, bytes, offset + start) != ssize_t(bytes)) {
            throw std::runtime_error(std::string("Read failed for ") + gguf_get_tensor_name(meta.get(), id));
        }
    }
};

// Publish the completed file atomically without replacing any existing path.
struct Output {
    std::string path;
    int fd;
    explicit Output(const char * target) : path(std::string(target) + ".tmp.XXXXXX"), fd(mkstemp(path.data())) {
        if (fd < 0) throw std::runtime_error(strerror(errno));
    }
    ~Output() {
        close(fd);
        unlink(path.c_str());
    }
    void write(const void * data, size_t bytes, size_t offset) const {
        if (pwrite(fd, data, bytes, offset) != ssize_t(bytes)) throw std::runtime_error("Write failed");
    }
};

static bool selected(const std::string & name) {
    if (name == "output.weight" || name == "output_hc_up.weight" || name == "output_hc_down.weight") return true;
    if (name.compare(0, 4, "blk.") != 0) return false;
    const std::string key = name.substr(name.find('.', 4) + 1);
    return key == "attn_qkv_gate.weight" || key == "ssm_out.weight" ||
           key == "attn_q.weight" || key == "attn_k.weight" || key == "attn_v.weight" ||
           key == "attn_output.weight" || key == "hc_attn_down_inject.weight" ||
           key == "hc_attn_up.weight" || key == "hc_ffn_down_inject.weight" || key == "hc_ffn_up.weight" ||
           key == "ffn_down_shexp.weight" || key == "ffn_gate_shexp.weight" || key == "ffn_up_shexp.weight";
}

static std::vector<float> importance(const Input & im, const std::string & name, size_t width) {
    const auto sums = gguf_find_tensor(im.meta.get(), (name + ".in_sum2").c_str());
    const auto counts = gguf_find_tensor(im.meta.get(), (name + ".counts").c_str());
    if (sums < 0 && counts < 0) return {};
    if (sums < 0 || counts < 0 || gguf_get_tensor_type(im.meta.get(), sums) != GGML_TYPE_F32 ||
        gguf_get_tensor_type(im.meta.get(), counts) != GGML_TYPE_F32 ||
        gguf_get_tensor_size(im.meta.get(), sums) != width * sizeof(float) ||
        gguf_get_tensor_size(im.meta.get(), counts) != sizeof(float)) {
        throw std::runtime_error("Incompatible calibration for " + name);
    }
    float count;
    im.read(counts, &count, sizeof(count));
    if (!std::isfinite(count) || count <= 0) throw std::runtime_error("Invalid count for " + name);
    std::vector<float> weights(width);
    im.read(sums, weights.data(), width * sizeof(float));
    for (auto & w : weights) {
        w /= count;
        if (!std::isfinite(w) || w < 0) throw std::runtime_error("Invalid calibration for " + name);
    }
    return weights;
}

int main(int argc, char ** argv) try {
    if (argc != 4) throw std::runtime_error("Usage: qwen4-dense IQ3_CORE.gguf IMATRIX.gguf NEW_OVERLAY.gguf");
    if (access(argv[3], F_OK) == 0) throw std::runtime_error("Output already exists");
    const Input core(argv[1]), im(argv[2]);
    Gguf shard(gguf_init_empty(), gguf_free);
    gguf_set_val_str(shard.get(), "qwen4.overlay", "dense-v1");
    struct Job {
        int64_t id;
        ggml_tensor * tensor;
        std::vector<float> weights;
    };
    std::vector<Job> jobs;
    size_t calibrated = 0;
    for (int64_t id = 0; id < gguf_get_n_tensors(core.meta.get()); ++id) {
        const char * name = gguf_get_tensor_name(core.meta.get(), id);
        if (!selected(name)) continue;
        auto * t = ggml_get_tensor(core.tensors, name);
        if (!t || (t->type != GGML_TYPE_BF16 && t->type != GGML_TYPE_Q8_0) ||
            ggml_n_dims(t) != 2 || t->ne[0] % 32 != 0 || t->ne[0] > 8192) {
            throw std::runtime_error(std::string("Unexpected input matrix ") + name);
        }
        gguf_add_tensor(shard.get(), t);
        gguf_set_tensor_type(shard.get(), name, GGML_TYPE_Q4_0);
        jobs.push_back({id, t, importance(im, name, t->ne[0])});
        calibrated += !jobs.back().weights.empty();
    }
    if (jobs.size() != 383 || calibrated < 380) throw std::runtime_error("Expected Qwen4-35B-A3B IQ3 and its imatrix");
    Output out(argv[3]);
    std::vector<char> header(gguf_get_meta_size(shard.get()));
    gguf_get_meta_data(shard.get(), header.data());
    out.write(header.data(), header.size(), 0);

    // Limit each worker to 512K elements, even for the 248320-row vocabulary projection.
    std::atomic<size_t> next{0};
    auto worker = [&]() {
        std::vector<float> values(512 * 1024);
        std::vector<char> src(values.size() * 2), dst(values.size());
        for (size_t i = next++; i < jobs.size(); i = next++) {
            const auto & j = jobs[i];
            const int64_t width = j.tensor->ne[0], rows = j.tensor->ne[1];
            const size_t in_row = ggml_row_size(j.tensor->type, width);
            const size_t out_row = ggml_row_size(GGML_TYPE_Q4_0, width);
            const size_t start = header.size() + gguf_get_tensor_offset(shard.get(), i);
            const auto expand = ggml_get_type_traits(j.tensor->type)->to_float;
            for (int64_t row = 0; row < rows;) {
                const int64_t n = std::min<int64_t>(rows - row, values.size() / width);
                core.read(j.id, src.data(), n * in_row, row * in_row);
                expand(src.data(), values.data(), n * width);
                const size_t bytes = ggml_quantize_chunk(GGML_TYPE_Q4_0, values.data(), dst.data(), 0, n, width,
                                                         j.weights.empty() ? nullptr : j.weights.data());
                if (bytes != n * out_row || !ggml_validate_row_data(GGML_TYPE_Q4_0, dst.data(), bytes)) {
                    throw std::runtime_error(std::string("Invalid Q4_0 output for ") + j.tensor->name);
                }
                out.write(dst.data(), bytes, start + row * out_row);
                row += n;
            }
        }
    };
    std::vector<std::future<void>> workers;
    for (int i = 0; i < 6; ++i) workers.push_back(std::async(std::launch::async, worker));
    for (auto & task : workers) task.get();
    if (fsync(out.fd) || link(out.path.c_str(), argv[3])) throw std::runtime_error(strerror(errno));
    printf("Created %s with %zu Q4_0 tensors (%zu calibrated)\n", argv[3], jobs.size(), calibrated);
    return 0;
} catch (const std::exception & ex) {
    fprintf(stderr, "%s\n", ex.what());
    return 1;
}
