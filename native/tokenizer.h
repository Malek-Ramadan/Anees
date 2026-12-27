#pragma once

#import <Foundation/Foundation.h>
#include <array>
#include <cstdint>
#include <fstream>
#include <limits>
#include <queue>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>

// Text-only Qwen4-35B-A3B BPE. The only GGUF data needed here is the metadata.
class Tokenizer {
    struct Reader {
        std::ifstream file;
        explicit Reader(const std::string & path) : file(path, std::ios::binary) {
            file.exceptions(std::ios::badbit | std::ios::failbit);
        }
        template<class T> T read() {
            T value;
            file.read(reinterpret_cast<char *>(&value), sizeof(value));
            return value;
        }
        std::string str() {
            const auto n = read<uint64_t>();
            if (n > (1u << 20)) throw std::runtime_error("Oversized GGUF tokenizer field");
            std::string s(n, '\0');
            file.read(s.data(), n);
            return s;
        }
        void skip(uint32_t type, uint64_t count = 1) {
            static constexpr int bytes[] = {1,1,2,2,4,4,4,1,0,0,8,8,8};
            if (type >= 13 || type == 9 || count > (1u << 22)) throw std::runtime_error("Invalid GGUF field");
            if (type == 8) {
                for (uint64_t i = 0; i < count; ++i) str();
            } else {
                file.seekg(count * bytes[type], std::ios::cur);
            }
        }
    };

    static constexpr int normal = 248044, start = 248045, end = 248046;
    static constexpr int toolCallStart = 248058, toolCallEnd = 248059;
    static constexpr int thinkStart = 248068, thinkEnd = 248069;
    struct Merge { int rank, token; };
    std::vector<std::string> pieces;
    std::unordered_map<std::string, int> ids;
    std::unordered_map<uint64_t, Merge> merges;
    std::array<int, 256> byteIDs{};
    std::string systemNote;

    // GPT-2 stores bytes that are not printable Latin-1 as characters U+0100 through U+0143.
    static std::string raw(const std::string & encoded) {
        static const auto bytes = [] {
            std::array<int, 324> result{};
            result.fill(-1);
            int high = 256;
            for (int b = 0; b < 256; ++b) {
                const bool direct = (b >= 33 && b <= 126) || (b >= 161 && b <= 172) || b >= 174;
                result[direct ? b : high++] = b;
            }
            return result;
        }();
        std::string s;
        for (size_t i = 0; i < encoded.size(); ++i) {
            unsigned cp = static_cast<unsigned char>(encoded[i]);
            if (cp >= 128) {
                if (cp < 194 || cp > 197 || ++i == encoded.size() || (encoded[i] & 192) != 128)
                    throw std::runtime_error("Malformed GPT-2 byte encoding");
                cp = ((cp & 31) << 6) | (encoded[i] & 63);
            }
            if (cp >= bytes.size() || bytes[cp] < 0) throw std::runtime_error("Unexpected GPT-2 codepoint");
            s += static_cast<char>(bytes[cp]);
        }
        return s;
    }

    static uint64_t key(int a, int b) { return (uint64_t(a) << 32) | uint32_t(b); }

    void bpe(const std::string & word, std::vector<int> & out) const {
        // Qwen4 uses ignore_merges when the entire pre-token already has an ID.
        if (auto it = ids.find(word); it != ids.end()) {
            out.push_back(it->second);
            return;
        }
        struct Symbol { int id, prev, next; };
        struct Pair {
            int rank, left;
            bool operator<(const Pair & p) const {
                return rank == p.rank ? left > p.left : rank > p.rank;
            }
        };
        std::priority_queue<Pair> queue;
        std::vector<Symbol> chain;
        const int count = int(word.size());
        chain.reserve(count);
        for (int i = 0; i < count; ++i)
            chain.push_back({byteIDs[static_cast<unsigned char>(word[i])], i - 1, i + 1});
        auto enqueue = [&](int i) {
            if (i < 0 || chain[i].next == count) return;
            auto it = merges.find(key(chain[i].id, chain[chain[i].next].id));
            if (it != merges.end()) queue.push({it->second.rank, i});
        };
        for (int i = 0; i < count; ++i) enqueue(i);
        while (!queue.empty()) {
            const auto pair = queue.top();
            queue.pop();
            Symbol & a = chain[pair.left];
            if (a.id < 0 || a.next == count) continue;
            Symbol & b = chain[a.next];
            auto it = merges.find(key(a.id, b.id));
            if (it == merges.end() || it->second.rank != pair.rank) continue;
            a.id = it->second.token;
            a.next = b.next;
            b.id = -1;
            if (a.next != count) chain[a.next].prev = pair.left;
            enqueue(a.prev);
            enqueue(pair.left);
        }
        for (const auto & symbol : chain) if (symbol.id >= 0) out.push_back(symbol.id);
    }

protected:
    Tokenizer()=default;
public:
    virtual ~Tokenizer()=default;
    explicit Tokenizer(const std::string & corePath, const std::string &note={}) : systemNote(note) {
        Reader r(corePath);
        if (r.read<uint32_t>() != 0x46554747 || r.read<uint32_t>() != 3) throw std::runtime_error("Expected GGUF v3");
        r.read<uint64_t>(); // tensor count
        const auto fields = r.read<uint64_t>();
        if (fields > 4096) throw std::runtime_error("Unexpected GGUF metadata size");
        bool qwen4 = false;
        std::vector<std::string> rules;
        for (uint64_t i = 0; i < fields; ++i) {
            const auto name = r.str();
            const auto type = r.read<uint32_t>();
            if (name == "tokenizer.ggml.pre" && type == 8) {
                qwen4 = r.str() == "qwen4";
            } else if (type == 9) {
                const auto item = r.read<uint32_t>();
                const auto n = r.read<uint64_t>();
                if (name == "tokenizer.ggml.tokens" || name == "tokenizer.ggml.merges") {
                    if (item != 8 || n > 250000) throw std::runtime_error("Invalid tokenizer array");
                    auto & dest = name == "tokenizer.ggml.tokens" ? pieces : rules;
                    dest.reserve(n);
                    for (uint64_t j = 0; j < n; ++j) dest.push_back(r.str());
                } else {
                    r.skip(item, n);
                }
            } else {
                r.skip(type);
            }
        }
        if (!qwen4 || pieces.size() != 248320 || rules.size() != 247587 ||
            pieces[normal] != "<|endoftext|>" || pieces[start] != "<|im_start|>" || pieces[end] != "<|im_end|>" ||
            pieces[thinkStart] != "<think>" || pieces[thinkEnd] != "</think>")
            throw std::runtime_error("Expected the Qwen4-35B-A3B tokenizer");
        ids.reserve(normal);
        for (int i = 0; i < normal; ++i) {
            pieces[i] = raw(pieces[i]);
            ids.emplace(pieces[i], i);
        }
        for (int i = 248077; i < int(pieces.size()); ++i) pieces[i].clear(); // unused padding IDs
        for (int i = 0; i < 256; ++i) byteIDs[i] = ids.at(std::string(1, char(i)));
        merges.reserve(rules.size());
        for (int i = 0; i < int(rules.size()); ++i) {
            const auto pos = rules[i].find(' ');
            if (pos == std::string::npos) throw std::runtime_error("Invalid tokenizer merge");
            auto a = raw(rules[i].substr(0, pos)), b = raw(rules[i].substr(pos + 1));
            merges.emplace(key(ids.at(a), ids.at(b)), Merge{i, ids.at(a + b)});
        }
    }

    virtual std::vector<int> encode(const std::string & text) const {
        std::vector<int> tokens;
        @autoreleasepool {
            static NSRegularExpression * split = [[NSRegularExpression alloc]
                initWithPattern:@"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\\r\\n\\p{L}\\p{N}]?[\\p{L}\\p{M}]+|\\p{N}| ?[^\\s\\p{L}\\p{M}\\p{N}]+[\\r\\n]*|\\s*[\\r\\n]+|\\s+(?!\\S)|\\s+"
                options:0 error:nullptr];
            NSString * input = [[NSString alloc] initWithBytes:text.data() length:text.size() encoding:NSUTF8StringEncoding];
#if !__has_feature(objc_arc)
            [input autorelease];
#endif
            if (!input || !split) throw std::runtime_error("Unable to tokenize UTF-8 text");
            for (NSTextCheckingResult * m in [split matchesInString:input options:0 range:NSMakeRange(0, input.length)]) {
                NSData * bytes = [[input substringWithRange:m.range] dataUsingEncoding:NSUTF8StringEncoding];
                bpe(std::string(static_cast<const char *>(bytes.bytes), bytes.length), tokens);
            }
        }
        return tokens;
    }

    virtual void setSystemNote(const std::string & note) { systemNote = note; }

    // A token can contain just part of a UTF-8 sequence. Decode after joining the bytes.
    virtual std::string piece(int id) const { return pieces.at(id); }

    // Static system+user-turn header tokens that precede the user content on a fresh turn.
    std::vector<int> turnSystemPrefix(bool think) const {
        std::vector<int> out;
        auto append = [&](const std::string & s) {
            auto more = encode(s);
            out.insert(out.end(), more.begin(), more.end());
        };
        out.push_back(start);
        append(think ? "system\nReasoning effort is set to high." : "system\nReasoning effort is set to off.");
        if(!systemNote.empty()) append("\n" + systemNote);
        out.push_back(end);
        append("\n");
        out.push_back(start);
        append("user\n");
        return out;
    }

    // The caller leaves the previous stop token out of the cache. Insert it on the next turn.
    virtual std::vector<int> turn(const std::string & user, bool first, bool think,
                          const std::vector<int> &prefix={},unsigned *prefixAt=nullptr) const {
        std::vector<int> out;
        auto append = [&](const std::string & s) {
            auto more = encode(s);
            out.insert(out.end(), more.begin(), more.end());
        };
        if (first) {
            out.push_back(start);
            append(think ? "system\nReasoning effort is set to high." : "system\nReasoning effort is set to off.");
            if(!systemNote.empty()) append("\n" + systemNote);
        }
        out.push_back(end);
        append("\n");
        out.push_back(start);
        if(prefix.empty()) append("user\n" + user);
        else {
            append("user\n");
            if(prefixAt) *prefixAt=unsigned(out.size());
            out.insert(out.end(),prefix.begin(),prefix.end());
            append(user);
        }
        out.push_back(end);
        append("\n");
        out.push_back(start);
        append("assistant\n");
        out.push_back(thinkStart);
        if (!think) out.push_back(thinkEnd);
        return out;
    }

    static bool startsThinking(int id) { return id==thinkStart; }
    static bool endsThinking(int id) { return id==thinkEnd; }

    static constexpr int imStartToken() { return start; }
    static constexpr int imEndToken() { return end; }
    static constexpr int toolCallStartToken() { return toolCallStart; }
    static constexpr int toolCallEndToken() { return toolCallEnd; }
    static constexpr int thinkingStartToken() { return thinkStart; }
    static constexpr int thinkingEndToken() { return thinkEnd; }
    static constexpr std::array<int,5> stops={normal,end,248063,248064,248065};
    static bool stop(int id) {
        for(int token:stops) if(id==token) return true;
        return false;
    }
    // A Think turn must transition to ordinary text before it may stop.
    static void maskAnswerControls(float *logits,bool needsText) {
        constexpr float disabled=-std::numeric_limits<float>::infinity();
        logits[thinkStart]=logits[thinkEnd]=disabled;
        if(needsText) for(int id:stops) logits[id]=disabled;
    }
};
