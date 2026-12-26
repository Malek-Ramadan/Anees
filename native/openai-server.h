#pragma once
#include "chat.h"
#include <arpa/inet.h>
#include <atomic>
#include <cerrno>
#include <csignal>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <fstream>
#include <mutex>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <sstream>
#include <sys/socket.h>
#include <thread>
#include <unistd.h>
#include <unordered_map>

namespace q4 {
namespace openai {

struct ServerConfig {
    uint16_t port = 8083;
    std::string modelName = "qwen4-35b-a3b";
    std::string apiKey;
};

inline std::string toLowerAscii(std::string s) {
    for (char &c : s) {
        if (c >= 'A' && c <= 'Z') c = char(c - 'A' + 'a');
    }
    return s;
}

inline std::string trimAscii(const std::string &s) {
    size_t a = 0, b = s.size();
    while (a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\r' || s[a] == '\n')) ++a;
    while (b > a && (s[b - 1] == ' ' || s[b - 1] == '\t' || s[b - 1] == '\r' || s[b - 1] == '\n')) --b;
    return s.substr(a, b - a);
}

inline bool constantTimeEqual(const std::string &a, const std::string &b) {
    if (a.size() != b.size()) return false;
    unsigned char diff = 0;
    for (size_t i = 0; i < a.size(); ++i) diff |= static_cast<unsigned char>(a[i] ^ b[i]);
    return diff == 0;
}

inline std::string readApiKeyFile(const std::string &path) {
    std::ifstream in(path);
    if (!in) throw std::runtime_error("Cannot open API key file: " + path);
    std::ostringstream ss;
    ss << in.rdbuf();
    std::string key = trimAscii(ss.str());
    if (key.empty()) throw std::runtime_error("API key file is empty: " + path);
    return key;
}

inline NSString *toNSString(const std::string &s) {
    NSString *ns = [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSUTF8StringEncoding];
    if (ns) return ns;
    // Fallback: replace invalid UTF-8 sequences safely instead of returning nil.
    NSData *data = [NSData dataWithBytes:s.data() length:s.size()];
    return [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] ?: @"";
}

inline std::string fromNSString(NSString *s) {
    if (!s) return {};
    NSData *data = [s dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return {};
    return std::string(static_cast<const char *>(data.bytes), data.length);
}

inline std::string toJson(id obj) {
    NSError *err = nil;
    NSJSONWritingOptions opts = 0;
    if (@available(macOS 10.15, *)) opts |= NSJSONWritingWithoutEscapingSlashes;
    NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:opts error:&err];
    if (!data || err) throw std::runtime_error("Failed to serialize JSON response");
    return std::string(static_cast<const char *>(data.bytes), data.length);
}

// Extract the longest prefix of complete UTF-8 codepoints from `pending`,
// leaving at most 3 trailing incomplete bytes in `pending`.
inline std::string drainCompleteUtf8(std::string &pending) {
    size_t i = 0;
    const size_t n = pending.size();
    while (i < n) {
        unsigned char c = static_cast<unsigned char>(pending[i]);
        size_t need = 1;
        if (c < 0x80) need = 1;
        else if ((c & 0xE0) == 0xC0) need = 2;
        else if ((c & 0xF0) == 0xE0) need = 3;
        else if ((c & 0xF8) == 0xF0) need = 4;
        else {
            // Invalid leading byte: advance by 1 so it won't stall.
            ++i;
            continue;
        }
        if (i + need > n) break;
        i += need;
    }
    if (i == 0) return {};
    std::string out = pending.substr(0, i);
    pending.erase(0, i);
    return out;
}

struct ParsedToolCall {
    std::string id;
    std::string name;
    std::string argumentsJson;
};

// Map tool name -> parameter name -> JSON schema type (e.g. "integer", "boolean", "string").
using ToolParamTypes = std::unordered_map<std::string, std::unordered_map<std::string, std::string>>;

inline ToolParamTypes extractToolParamTypes(NSArray *tools) {
    ToolParamTypes result;
    if (![tools isKindOfClass:[NSArray class]]) return result;
    for (id item in tools) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *dict = item;
        NSDictionary *fn = [dict[@"function"] isKindOfClass:[NSDictionary class]] ? dict[@"function"] : dict;
        if (![fn[@"name"] isKindOfClass:[NSString class]]) continue;
        std::string fnName = fromNSString(fn[@"name"]);
        NSDictionary *params = fn[@"parameters"];
        if (![params isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *props = params[@"properties"];
        if (![props isKindOfClass:[NSDictionary class]]) continue;
        auto &map = result[fnName];
        for (id key in props) {
            if (![key isKindOfClass:[NSString class]]) continue;
            id spec = props[key];
            if ([spec isKindOfClass:[NSDictionary class]] && [spec[@"type"] isKindOfClass:[NSString class]]) {
                map[fromNSString(key)] = fromNSString(spec[@"type"]);
            }
        }
    }
    return result;
}

inline id parseToolArgValue(const std::string &raw, const std::string &schemaType) {
    if (schemaType == "string") return toNSString(raw);
    std::string trimmed = trimAscii(raw);
    if (!trimmed.empty()) {
        if (trimmed == "true") return @YES;
        if (trimmed == "false") return @NO;
        if (trimmed == "null") return [NSNull null];
        const bool looksStructured = trimmed[0] == '{' || trimmed[0] == '[';
        const bool wantsJson = schemaType == "integer" || schemaType == "number" ||
                               schemaType == "boolean" || schemaType == "array" || schemaType == "object";
        if (looksStructured || wantsJson) {
            NSData *data = [NSData dataWithBytes:trimmed.data() length:trimmed.size()];
            NSError *err = nil;
            id parsed = [NSJSONSerialization JSONObjectWithData:data
                                                        options:NSJSONReadingFragmentsAllowed
                                                          error:&err];
            if (parsed && !err) {
                if (schemaType == "integer" || schemaType == "number") {
                    if ([parsed isKindOfClass:[NSNumber class]]) return parsed;
                } else if (schemaType == "boolean") {
                    if ([parsed isKindOfClass:[NSNumber class]]) return parsed;
                } else if (schemaType == "array") {
                    if ([parsed isKindOfClass:[NSArray class]]) return parsed;
                } else if (schemaType == "object") {
                    if ([parsed isKindOfClass:[NSDictionary class]]) return parsed;
                } else if (looksStructured) {
                    return parsed;
                }
            }
        }
    }
    return toNSString(raw);
}

// Parse one Qwen4 `<tool_call>...</tool_call>` inner body:
//   <function=NAME>
//   <parameter=KEY>
//   VALUE
//   </parameter>
//   </function>
inline bool parseQwenToolCallBody(const std::string &body,
                                  const ToolParamTypes &paramTypes,
                                  const std::string &callId,
                                  ParsedToolCall &out) {
    const std::string fnPrefix = "<function=";
    size_t fnStart = body.find(fnPrefix);
    if (fnStart == std::string::npos) return false;
    size_t fnNameStart = fnStart + fnPrefix.size();
    size_t fnNameEnd = body.find('>', fnNameStart);
    if (fnNameEnd == std::string::npos) return false;
    std::string fnName = trimAscii(body.substr(fnNameStart, fnNameEnd - fnNameStart));
    if (fnName.empty()) return false;

    size_t fnClose = body.find("</function>", fnNameEnd + 1);
    std::string paramRegion = (fnClose == std::string::npos)
        ? body.substr(fnNameEnd + 1)
        : body.substr(fnNameEnd + 1, fnClose - (fnNameEnd + 1));

    const std::unordered_map<std::string, std::string> *schemaMap = nullptr;
    if (auto it = paramTypes.find(fnName); it != paramTypes.end()) schemaMap = &it->second;

    NSMutableDictionary *args = [NSMutableDictionary dictionary];
    const std::string pPrefix = "<parameter=";
    const std::string pClose = "</parameter>";
    size_t pos = 0;
    while (true) {
        size_t pStart = paramRegion.find(pPrefix, pos);
        if (pStart == std::string::npos) break;
        size_t nameStart = pStart + pPrefix.size();
        size_t nameEnd = paramRegion.find('>', nameStart);
        if (nameEnd == std::string::npos) break;
        std::string pName = trimAscii(paramRegion.substr(nameStart, nameEnd - nameStart));
        size_t valStart = nameEnd + 1;
        size_t valEnd = paramRegion.find(pClose, valStart);
        if (valEnd == std::string::npos) break;
        std::string val = paramRegion.substr(valStart, valEnd - valStart);
        // Strip the single leading and trailing newline inserted by Qwen4's XML format.
        if (!val.empty() && val.front() == '\n') val.erase(0, 1);
        else if (val.size() >= 2 && val[0] == '\r' && val[1] == '\n') val.erase(0, 2);
        if (!val.empty() && val.back() == '\n') val.pop_back();
        if (!val.empty() && val.back() == '\r') val.pop_back();

        std::string schemaType;
        if (schemaMap) {
            if (auto sit = schemaMap->find(pName); sit != schemaMap->end()) schemaType = sit->second;
        }
        if (!pName.empty()) args[toNSString(pName)] = parseToolArgValue(val, schemaType);
        pos = valEnd + pClose.size();
    }
    out.id = callId;
    out.name = fnName;
    out.argumentsJson = toJson(args);
    return true;
}

inline std::string extractTextContent(id content) {
    if (!content || content == [NSNull null]) return {};
    if ([content isKindOfClass:[NSString class]]) return fromNSString(content);
    if ([content isKindOfClass:[NSArray class]]) {
        std::string out;
        for (id item in (NSArray *)content) {
            if ([item isKindOfClass:[NSString class]]) {
                out += fromNSString(item);
            } else if ([item isKindOfClass:[NSDictionary class]]) {
                NSDictionary *part = item;
                NSString *type = [part[@"type"] isKindOfClass:[NSString class]] ? part[@"type"] : @"";
                if ([type isEqualToString:@"text"] || [type isEqualToString:@"input_text"]) {
                    if ([part[@"text"] isKindOfClass:[NSString class]]) out += fromNSString(part[@"text"]);
                } else if ([type isEqualToString:@"image_url"] || [type isEqualToString:@"image"]) {
                    out += "[image omitted]";
                }
            }
        }
        return out;
    }
    if ([NSJSONSerialization isValidJSONObject:content]) return toJson(content);
    return {};
}

inline void appendToolsPromptTokens(const Tokenizer &tok, NSArray *tools, std::vector<int> &out) {
    auto appendText = [&](const std::string &s) {
        if (s.empty()) return;
        auto ids = tok.encode(s);
        out.insert(out.end(), ids.begin(), ids.end());
    };
    std::string prefix = "\n\n# Tools\n\nYou may call one or more functions to assist with the user query.\n\n"
                         "You are provided with function signatures within <tools></tools> XML tags:\n<tools>\n";
    for (id tool in tools) {
        if (![tool isKindOfClass:[NSDictionary class]])
            throw std::runtime_error("Expected each tool definition to be a JSON object.");
        NSDictionary *dict = tool;
        NSDictionary *normalized = dict;
        if (!([dict[@"type"] isKindOfClass:[NSString class]] && [dict[@"type"] isEqualToString:@"function"] && dict[@"function"])) {
            normalized = dict[@"function"] ? @{@"type": @"function", @"function": dict[@"function"]}
                                           : @{@"type": @"function", @"function": dict};
        }
        prefix += toJson(normalized) + "\n";
    }
    prefix += "</tools>\n\nIf you choose to call a function, use exactly this format:\n";
    appendText(prefix);
    out.push_back(Tokenizer::toolCallStartToken());
    appendText("\n<function={function-name}>\n<parameter={parameter-name}>\n{parameter-value}\n</parameter>\n</function>\n");
    out.push_back(Tokenizer::toolCallEndToken());
}

inline void appendToolCallsTokens(const Tokenizer &tok, NSArray *toolCalls, std::vector<int> &out) {
    auto appendText = [&](const std::string &s) {
        if (s.empty()) return;
        auto ids = tok.encode(s);
        out.insert(out.end(), ids.begin(), ids.end());
    };
    for (id item in toolCalls) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *tc = item;
        NSDictionary *fn = [tc[@"function"] isKindOfClass:[NSDictionary class]] ? tc[@"function"] : tc;
        std::string name = [fn[@"name"] isKindOfClass:[NSString class]] ? fromNSString(fn[@"name"]) : "";
        out.push_back(Tokenizer::toolCallStartToken());
        std::string body = "\n<function=" + name + ">\n";
        id argsObj = fn[@"arguments"];
        NSDictionary *argsDict = nil;
        if ([argsObj isKindOfClass:[NSDictionary class]]) {
            argsDict = argsObj;
        } else if ([argsObj isKindOfClass:[NSString class]]) {
            std::string raw = trimAscii(fromNSString(argsObj));
            if (!raw.empty()) {
                NSData *data = [NSData dataWithBytes:raw.data() length:raw.size()];
                id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                if ([parsed isKindOfClass:[NSDictionary class]]) argsDict = parsed;
            }
        }
        if (argsDict) {
            NSArray *keys = [[argsDict allKeys] sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
                return [[a description] compare:[b description]];
            }];
            for (id k in keys) {
                std::string kStr = [k isKindOfClass:[NSString class]] ? fromNSString(k) : fromNSString([k description]);
                id v = argsDict[k];
                std::string vStr;
                if ([v isKindOfClass:[NSString class]]) vStr = fromNSString(v);
                else if (v == [NSNull null]) vStr = "null";
                else if ([v isKindOfClass:[NSNumber class]]) {
                    if (CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID())
                        vStr = [v boolValue] ? "true" : "false";
                    else
                        vStr = fromNSString([v stringValue]);
                } else if ([NSJSONSerialization isValidJSONObject:v]) {
                    vStr = toJson(v);
                }
                body += "<parameter=" + kStr + ">\n" + vStr + "\n</parameter>\n";
            }
        }
        body += "</function>\n";
        appendText(body);
        out.push_back(Tokenizer::toolCallEndToken());
    }
}

// Reorder consecutive role=="tool" runs to match the preceding assistant tool_calls IDs,
// matching Qwen4's GGUF chat template.
inline NSArray *orderToolResults(NSArray *messages) {
    NSMutableArray *ordered = [NSMutableArray arrayWithCapacity:messages.count];
    NSMutableArray<NSString *> *callIds = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *pending = [NSMutableArray array];
    NSMutableArray<NSNumber *> *pendingPos = [NSMutableArray array];
    bool unresolved = false;

    auto flushPending = [&] {
        if (pending.count == 0) return;
        if (!unresolved) {
            NSMutableArray<NSNumber *> *indices = [NSMutableArray arrayWithCapacity:pending.count];
            for (NSUInteger i = 0; i < pending.count; ++i) [indices addObject:@(i)];
            [indices sortUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
                return [pendingPos[a.unsignedIntegerValue] compare:pendingPos[b.unsignedIntegerValue]];
            }];
            for (NSNumber *idx in indices) [ordered addObject:pending[idx.unsignedIntegerValue]];
        } else {
            [ordered addObjectsFromArray:pending];
        }
        [pending removeAllObjects];
        [pendingPos removeAllObjects];
        unresolved = false;
    };

    for (id item in messages) {
        if (![item isKindOfClass:[NSDictionary class]])
            throw std::runtime_error("Each message must be a JSON object.");
        NSDictionary *msg = item;
        NSString *role = [msg[@"role"] isKindOfClass:[NSString class]] ? msg[@"role"] : @"";
        if (![role isEqualToString:@"tool"]) {
            flushPending();
            if ([role isEqualToString:@"assistant"]) {
                [callIds removeAllObjects];
                id tcs = msg[@"tool_calls"];
                if ([tcs isKindOfClass:[NSArray class]]) {
                    for (id call in (NSArray *)tcs) {
                        if ([call isKindOfClass:[NSDictionary class]] && call[@"id"] && call[@"id"] != [NSNull null]) {
                            [callIds addObject:[call[@"id"] description]];
                        }
                    }
                }
            }
            [ordered addObject:msg];
        } else {
            NSString *cid = (msg[@"tool_call_id"] && msg[@"tool_call_id"] != [NSNull null])
                ? [msg[@"tool_call_id"] description] : nil;
            NSInteger matched = -1;
            if (cid) {
                for (NSUInteger i = 0; i < callIds.count; ++i) {
                    if ([callIds[i] isEqualToString:cid]) { matched = NSInteger(i); break; }
                }
            }
            if (matched < 0) unresolved = true;
            [pending addObject:msg];
            [pendingPos addObject:@(matched)];
        }
    }
    flushPending();
    return ordered;
}

// Tokenize an OpenAI chat request using Qwen4's official control token layout.
// All untrusted text is passed through tok.encode() so control tokens cannot be injected.
inline std::vector<int> formatChatTokens(const Tokenizer &tok,
                                         NSArray *messages,
                                         NSArray *tools,
                                         bool enableThinking,
                                         const std::string &reasoningEffort) {
    if (![messages isKindOfClass:[NSArray class]] || messages.count == 0)
        throw std::runtime_error("messages must be a non-empty array.");
    std::vector<int> out;
    auto appendText = [&](const std::string &s) {
        if (s.empty()) return;
        auto ids = tok.encode(s);
        out.insert(out.end(), ids.begin(), ids.end());
    };
    const std::string effort = enableThinking ? (reasoningEffort.empty() ? "high" : reasoningEffort) : "off";

    // Header system turn with reasoning effort and optional tool definitions.
    out.push_back(Tokenizer::imStartToken());
    appendText("system\nReasoning effort is set to " + effort + ".");
    if ([tools isKindOfClass:[NSArray class]] && tools.count > 0) {
        appendToolsPromptTokens(tok, tools, out);
    }
    out.push_back(Tokenizer::imEndToken());
    appendText("\n");

    NSArray *ordered = orderToolResults(messages);
    for (NSDictionary *msg in ordered) {
        std::string role = [msg[@"role"] isKindOfClass:[NSString class]] ? fromNSString(msg[@"role"]) : "";
        if (role == "developer") role = "system";
        if (role == "system" || role == "user") {
            out.push_back(Tokenizer::imStartToken());
            appendText(role + "\n" + extractTextContent(msg[@"content"]));
            out.push_back(Tokenizer::imEndToken());
            appendText("\n");
        } else if (role == "assistant") {
            std::string reasoning;
            if (msg[@"reasoning_content"] && msg[@"reasoning_content"] != [NSNull null])
                reasoning = extractTextContent(msg[@"reasoning_content"]);
            else if (msg[@"reasoning"] && msg[@"reasoning"] != [NSNull null])
                reasoning = extractTextContent(msg[@"reasoning"]);
            std::string content = extractTextContent(msg[@"content"]);
            out.push_back(Tokenizer::imStartToken());
            appendText("assistant\n");
            out.push_back(Tokenizer::thinkingStartToken());
            if (!reasoning.empty()) appendText(reasoning);
            out.push_back(Tokenizer::thinkingEndToken());
            if (!content.empty()) appendText(content);
            if ([msg[@"tool_calls"] isKindOfClass:[NSArray class]] && [(NSArray *)msg[@"tool_calls"] count] > 0) {
                appendToolCallsTokens(tok, msg[@"tool_calls"], out);
            }
            out.push_back(Tokenizer::imEndToken());
            appendText("\n");
        } else if (role == "tool") {
            out.push_back(Tokenizer::imStartToken());
            appendText("tool\n" + extractTextContent(msg[@"content"]) + "\n");
            out.push_back(Tokenizer::imEndToken());
            appendText("\n");
        } else {
            throw std::runtime_error("Unsupported message role: " + role);
        }
    }

    // Generation prompt.
    out.push_back(Tokenizer::imStartToken());
    appendText("assistant\n");
    out.push_back(Tokenizer::thinkingStartToken());
    if (!enableThinking) out.push_back(Tokenizer::thinkingEndToken());
    return out;
}

// Processes generated tokens into clean UTF-8 reasoning/content deltas,
// enforces stop sequences, and parses Qwen4 `<tool_call>` blocks when tools are enabled.
struct ResponseProcessor {
    bool inReasoning = false;
    bool parseTools = false;
    bool hitStop = false;
    std::vector<std::string> stopSequences;
    size_t maxStopLen = 0;
    ToolParamTypes paramTypes;
    std::string idPrefix;

    std::string reasoningUtf8;
    std::string answerUtf8;
    std::string stopPending;
    std::string toolPending;
    bool insideToolCall = false;

    std::string fullReasoning;
    std::string fullContent;
    std::vector<ParsedToolCall> toolCalls;

    std::function<void(const std::string &)> onReasoning;
    std::function<void(const std::string &)> onContent;
    std::function<void(const ParsedToolCall &, size_t)> onToolCall;

    ResponseProcessor(bool think,
                      bool enableToolParsing,
                      std::vector<std::string> stops,
                      ToolParamTypes types,
                      std::string callIdPrefix)
        : inReasoning(think),
          parseTools(enableToolParsing),
          stopSequences(std::move(stops)),
          paramTypes(std::move(types)),
          idPrefix(std::move(callIdPrefix)) {
        for (const auto &s : stopSequences) {
            if (s.size() > maxStopLen) maxStopLen = s.size();
        }
    }

    void emitContent(const std::string &s) {
        if (s.empty()) return;
        fullContent += s;
        if (onContent) onContent(s);
    }

    void emitReasoning(const std::string &s) {
        if (s.empty()) return;
        fullReasoning += s;
        if (onReasoning) onReasoning(s);
    }

    static size_t partialSuffixMatch(const std::string &buf, const std::string &needle) {
        const size_t maxCheck = std::min(buf.size(), needle.size() - 1);
        for (size_t len = maxCheck; len > 0; --len) {
            if (buf.compare(buf.size() - len, len, needle, 0, len) == 0) return len;
        }
        return 0;
    }

    void pushAnswerForTools(const std::string &chunk, bool finalFlush) {
        if (!parseTools) {
            emitContent(chunk);
            return;
        }
        static const std::string openTag = "<tool_call>";
        static const std::string closeTag = "</tool_call>";
        toolPending += chunk;
        while (!toolPending.empty()) {
            if (!insideToolCall) {
                size_t idx = toolPending.find(openTag);
                if (idx != std::string::npos) {
                    if (idx > 0) emitContent(toolPending.substr(0, idx));
                    toolPending.erase(0, idx + openTag.size());
                    insideToolCall = true;
                    continue;
                }
                if (finalFlush) {
                    emitContent(toolPending);
                    toolPending.clear();
                } else {
                    size_t hold = partialSuffixMatch(toolPending, openTag);
                    if (toolPending.size() > hold) {
                        emitContent(toolPending.substr(0, toolPending.size() - hold));
                        toolPending.erase(0, toolPending.size() - hold);
                    }
                }
                break;
            } else {
                size_t endIdx = toolPending.find(closeTag);
                if (endIdx != std::string::npos) {
                    std::string body = toolPending.substr(0, endIdx);
                    toolPending.erase(0, endIdx + closeTag.size());
                    insideToolCall = false;
                    ParsedToolCall tc;
                    std::string callId = idPrefix + "_" + std::to_string(toolCalls.size());
                    if (parseQwenToolCallBody(body, paramTypes, callId, tc)) {
                        size_t tcIndex = toolCalls.size();
                        toolCalls.push_back(tc);
                        if (onToolCall) onToolCall(tc, tcIndex);
                    } else {
                        emitContent(openTag + body + closeTag);
                    }
                    continue;
                }
                if (finalFlush) {
                    emitContent(openTag + toolPending);
                    toolPending.clear();
                    insideToolCall = false;
                }
                break;
            }
        }
    }

    void pushAnswerText(const std::string &text, bool finalFlush) {
        if (stopSequences.empty()) {
            pushAnswerForTools(text, finalFlush);
            return;
        }
        stopPending += text;
        size_t earliest = std::string::npos;
        for (const auto &s : stopSequences) {
            size_t idx = stopPending.find(s);
            if (idx != std::string::npos && (earliest == std::string::npos || idx < earliest)) {
                earliest = idx;
            }
        }
        if (earliest != std::string::npos) {
            std::string before = stopPending.substr(0, earliest);
            stopPending.clear();
            hitStop = true;
            pushAnswerForTools(before, true);
            return;
        }
        if (finalFlush) {
            std::string rest = std::move(stopPending);
            stopPending.clear();
            pushAnswerForTools(rest, true);
        } else if (stopPending.size() >= maxStopLen) {
            size_t safe = stopPending.size() - (maxStopLen - 1);
            std::string prefix = stopPending.substr(0, safe);
            stopPending.erase(0, safe);
            pushAnswerForTools(prefix, false);
        }
    }

    void accept(int tokenId, const std::string &piece) {
        if (hitStop) return;
        if (inReasoning) {
            if (Tokenizer::endsThinking(tokenId)) {
                if (!reasoningUtf8.empty()) {
                    emitReasoning(reasoningUtf8);
                    reasoningUtf8.clear();
                }
                inReasoning = false;
                return;
            }
            reasoningUtf8 += piece;
            std::string ready = drainCompleteUtf8(reasoningUtf8);
            if (!ready.empty()) emitReasoning(ready);
            return;
        }
        if (Tokenizer::startsThinking(tokenId)) {
            inReasoning = true;
            return;
        }
        if (Tokenizer::endsThinking(tokenId)) return;
        answerUtf8 += piece;
        std::string ready = drainCompleteUtf8(answerUtf8);
        if (!ready.empty()) pushAnswerText(ready, false);
    }

    void finish() {
        if (!reasoningUtf8.empty()) {
            emitReasoning(reasoningUtf8);
            reasoningUtf8.clear();
        }
        if (!hitStop) {
            std::string tail = std::move(answerUtf8);
            answerUtf8.clear();
            pushAnswerText(tail, true);
        }
    }
};

struct HttpRequest {
    std::string method;
    std::string path;
    std::unordered_map<std::string, std::string> headers;
    std::string body;
};

inline bool decodeChunkedBody(const std::string &raw, std::string &out, size_t maxBytes) {
    out.clear();
    size_t pos = 0;
    while (true) {
        size_t crlf = raw.find("\r\n", pos);
        if (crlf == std::string::npos) return false;
        std::string sizeHex = trimAscii(raw.substr(pos, crlf - pos));
        size_t semi = sizeHex.find(';');
        if (semi != std::string::npos) sizeHex = sizeHex.substr(0, semi);
        if (sizeHex.empty()) return false;
        size_t chunkLen = 0;
        try {
            size_t end = 0;
            chunkLen = std::stoull(sizeHex, &end, 16);
            if (end != sizeHex.size()) return false;
        } catch (...) { return false; }
        pos = crlf + 2;
        if (chunkLen == 0) {
            return pos + 2 <= raw.size() && raw.find("\r\n", pos) != std::string::npos;
        }
        if (out.size() + chunkLen > maxBytes) return false;
        if (pos + chunkLen + 2 > raw.size()) return false;
        out.append(raw, pos, chunkLen);
        pos += chunkLen;
        if (raw[pos] != '\r' || raw[pos + 1] != '\n') return false;
        pos += 2;
    }
}

inline bool sendAll(int fd, const void *buf, size_t len) {
    const char *p = static_cast<const char *>(buf);
    while (len > 0) {
        ssize_t n = ::send(fd, p, len, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            return false;
        }
        if (n == 0) return false;
        p += n;
        len -= size_t(n);
    }
    return true;
}

inline bool isPeerDisconnected(int fd) {
    struct pollfd pfd{};
    pfd.fd = fd;
    pfd.events = POLLIN | POLLHUP | POLLERR;
    int r = ::poll(&pfd, 1, 0);
    if (r < 0) return errno != EINTR;
    if (r == 0) return false;
    if (pfd.revents & (POLLHUP | POLLERR | POLLNVAL)) return true;
    if (pfd.revents & POLLIN) {
        char b = 0;
        ssize_t n = ::recv(fd, &b, 1, MSG_PEEK | MSG_DONTWAIT);
        if (n == 0) return true;
        if (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) return true;
    }
    return false;
}

inline bool isAllowedOrigin(const std::string &origin) {
    auto starts = [&](const char *prefix) {
        return origin.rfind(prefix, 0) == 0;
    };
    return starts("http://localhost") || starts("http://127.0.0.1") ||
           starts("https://localhost") || starts("https://127.0.0.1") ||
           starts("vscode-webview://");
}

inline std::string corsHeaders(const HttpRequest &req) {
    auto it = req.headers.find("origin");
    if (it == req.headers.end() || !isAllowedOrigin(it->second)) return {};
    return "Access-Control-Allow-Origin: " + it->second + "\r\n"
           "Access-Control-Allow-Headers: Authorization, Content-Type, X-API-Key, HTTP-Referer, X-Title\r\n"
           "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
           "Vary: Origin\r\n";
}

inline bool sendJsonResponse(int fd, int status, const char *reason,
                             const std::string &body, const std::string &extraHeaders = {}) {
    std::ostringstream hdr;
    hdr << "HTTP/1.1 " << status << " " << reason << "\r\n"
        << "Content-Type: application/json; charset=utf-8\r\n"
        << "Content-Length: " << body.size() << "\r\n"
        << "Cache-Control: no-store\r\n"
        << "Connection: close\r\n"
        << extraHeaders
        << "\r\n";
    std::string h = hdr.str();
    return sendAll(fd, h.data(), h.size()) && sendAll(fd, body.data(), body.size());
}

inline bool sendErrorResponse(int fd, int status, const char *reason,
                              const std::string &message, const char *type,
                              const std::string &extraHeaders = {}) {
    NSDictionary *payload = @{
        @"error": @{
            @"message": toNSString(message),
            @"type": toNSString(type),
            @"code": [NSNull null]
        }
    };
    return sendJsonResponse(fd, status, reason, toJson(payload), extraHeaders);
}

inline bool authorizeRequest(const HttpRequest &req, const std::string &apiKey) {
    if (apiKey.empty()) return true;
    if (auto it = req.headers.find("authorization"); it != req.headers.end()) {
        std::string val = trimAscii(it->second);
        if (val.size() > 7 && toLowerAscii(val.substr(0, 7)) == "bearer ") {
            if (constantTimeEqual(trimAscii(val.substr(7)), apiKey)) return true;
        }
    }
    if (auto it = req.headers.find("x-api-key"); it != req.headers.end()) {
        if (constantTimeEqual(trimAscii(it->second), apiKey)) return true;
    }
    return false;
}

inline bool readHttpRequest(int fd, HttpRequest &req, std::string &errOut) {
    static constexpr size_t maxHeaderBytes = 64 * 1024;
    static constexpr size_t maxBodyBytes = 16 * 1024 * 1024;
    std::string buf;
    buf.reserve(4096);
    size_t headerEnd = std::string::npos;
    char tmp[4096];

    while (headerEnd == std::string::npos) {
        ssize_t n = ::recv(fd, tmp, sizeof(tmp), 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            errOut = "Socket read failed";
            return false;
        }
        if (n == 0) {
            errOut = "Connection closed before HTTP headers completed";
            return false;
        }
        buf.append(tmp, size_t(n));
        headerEnd = buf.find("\r\n\r\n");
        if (headerEnd == std::string::npos && buf.size() > maxHeaderBytes) {
            errOut = "HTTP headers too large";
            return false;
        }
    }

    std::string headerBlock = buf.substr(0, headerEnd);
    std::string rest = buf.substr(headerEnd + 4);
    std::istringstream hs(headerBlock);
    std::string line;
    if (!std::getline(hs, line)) { errOut = "Missing request line"; return false; }
    if (!line.empty() && line.back() == '\r') line.pop_back();
    std::istringstream rl(line);
    std::string target, version;
    if (!(rl >> req.method >> target >> version)) { errOut = "Malformed request line"; return false; }
    size_t qPos = target.find('?');
    req.path = (qPos == std::string::npos) ? target : target.substr(0, qPos);

    while (std::getline(hs, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.empty()) continue;
        size_t colon = line.find(':');
        if (colon == std::string::npos) continue;
        std::string key = toLowerAscii(trimAscii(line.substr(0, colon)));
        std::string val = trimAscii(line.substr(colon + 1));
        req.headers[key] = val;
    }

    auto teIt = req.headers.find("transfer-encoding");
    const bool isChunked = teIt != req.headers.end() && toLowerAscii(teIt->second).find("chunked") != std::string::npos;
    if (isChunked) {
        while (true) {
            if (decodeChunkedBody(rest, req.body, maxBodyBytes)) return true;
            if (rest.size() > maxBodyBytes + 65536) { errOut = "Request body too large"; return false; }
            ssize_t n = ::recv(fd, tmp, sizeof(tmp), 0);
            if (n < 0) {
                if (errno == EINTR) continue;
                errOut = "Socket read failed during chunked body";
                return false;
            }
            if (n == 0) { errOut = "Incomplete chunked body"; return false; }
            rest.append(tmp, size_t(n));
        }
    }

    size_t contentLen = 0;
    if (auto clIt = req.headers.find("content-length"); clIt != req.headers.end()) {
        try {
            size_t end = 0;
            contentLen = std::stoull(clIt->second, &end);
            if (end != clIt->second.size()) { errOut = "Invalid Content-Length"; return false; }
        } catch (...) { errOut = "Invalid Content-Length"; return false; }
    }
    if (contentLen > maxBodyBytes) { errOut = "Request body too large"; return false; }

    req.body = std::move(rest);
    if (req.body.size() > contentLen) req.body.resize(contentLen);
    while (req.body.size() < contentLen) {
        ssize_t n = ::recv(fd, tmp, std::min(sizeof(tmp), contentLen - req.body.size()), 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            errOut = "Socket read failed during request body";
            return false;
        }
        if (n == 0) { errOut = "Incomplete request body"; return false; }
        req.body.append(tmp, size_t(n));
    }
    return true;
}

class OpenAIServer {
    Session &session;
    const ServerConfig cfg;
    const Options baseOptions;
    const int64_t createdAt;
    std::mutex engineMutex;
    std::atomic<uint64_t> nextReqId{1};
    std::atomic<bool> stopFlag{false};
    int listenFd = -1;

    static NSDictionary *makeModelObject(const std::string &modelId, int64_t created, unsigned ctx) {
        return @{
            @"id": toNSString(modelId),
            @"object": @"model",
            @"created": @(created),
            @"owned_by": @"anees-local",
            @"context_window": @(ctx),
            @"max_model_len": @(ctx)
        };
    }

    void handleChatCompletions(int fd, const HttpRequest &req, const std::string &cors) {
        @autoreleasepool {
            NSError *jsonErr = nil;
            NSData *bodyData = [NSData dataWithBytes:req.body.data() length:req.body.size()];
            id parsed = [NSJSONSerialization JSONObjectWithData:bodyData options:0 error:&jsonErr];
            if (![parsed isKindOfClass:[NSDictionary class]] || jsonErr) {
                sendErrorResponse(fd, 400, "Bad Request", "Request body must be valid JSON.", "invalid_request_error", cors);
                return;
            }
            NSDictionary *body = parsed;
            NSArray *messages = [body[@"messages"] isKindOfClass:[NSArray class]] ? body[@"messages"] : nil;
            if (!messages || messages.count == 0) {
                sendErrorResponse(fd, 400, "Bad Request", "Missing non-empty messages array.", "invalid_request_error", cors);
                return;
            }

            const std::string reqModel = ([body[@"model"] isKindOfClass:[NSString class]] && [(NSString *)body[@"model"] length] > 0)
                ? fromNSString(body[@"model"]) : cfg.modelName;
            const bool stream = [body[@"stream"] isKindOfClass:[NSNumber class]] && [body[@"stream"] boolValue];
            bool includeUsage = false;
            if ([body[@"stream_options"] isKindOfClass:[NSDictionary class]]) {
                id iu = body[@"stream_options"][@"include_usage"];
                if ([iu isKindOfClass:[NSNumber class]]) includeUsage = [iu boolValue];
            }

            NSArray *tools = nil;
            bool toolsSuppressed = [body[@"tool_choice"] isKindOfClass:[NSString class]] &&
                                   [body[@"tool_choice"] isEqualToString:@"none"];
            if (!toolsSuppressed && [body[@"tools"] isKindOfClass:[NSArray class]] && [(NSArray *)body[@"tools"] count] > 0) {
                tools = body[@"tools"];
            }

            Options reqOpt = baseOptions;
            reqOpt.keepWarm = true;
            reqOpt.timings = false;
            reqOpt.limit = baseOptions.limit;

            // Optional max_completion_tokens / max_tokens
            id maxTokObj = body[@"max_completion_tokens"] ?: body[@"max_tokens"];
            if ([maxTokObj isKindOfClass:[NSNumber class]]) {
                long long v = [maxTokObj longLongValue];
                if (v < 1) {
                    sendErrorResponse(fd, 400, "Bad Request", "max_tokens must be >= 1.", "invalid_request_error", cors);
                    return;
                }
                reqOpt.limit = unsigned(std::min<long long>(v, reqOpt.ctx));
            }
            if ([body[@"temperature"] isKindOfClass:[NSNumber class]]) {
                float t = [body[@"temperature"] floatValue];
                if (t < 0.f) {
                    sendErrorResponse(fd, 400, "Bad Request", "temperature must be >= 0.", "invalid_request_error", cors);
                    return;
                }
                reqOpt.temperature = t;
                reqOpt.greedy = (t == 0.f);
            }
            if ([body[@"top_p"] isKindOfClass:[NSNumber class]]) {
                float tp = [body[@"top_p"] floatValue];
                if (tp > 0.f && tp <= 1.f) reqOpt.topP = tp;
            }
            if ([body[@"presence_penalty"] isKindOfClass:[NSNumber class]]) {
                float pp = [body[@"presence_penalty"] floatValue];
                if (pp >= 0.f) reqOpt.presencePenalty = pp;
            }
            if ([body[@"seed"] isKindOfClass:[NSNumber class]]) {
                reqOpt.seed = unsigned([body[@"seed"] unsignedLongLongValue]);
            } else if (!reqOpt.greedy) {
                reqOpt.seed = std::random_device{}();
            }

            // Thinking / reasoning_effort overrides
            std::string reasoningEffort = reqOpt.thinking ? "high" : "off";
            id enableThinkObj = body[@"enable_thinking"];
            if (!enableThinkObj && [body[@"chat_template_kwargs"] isKindOfClass:[NSDictionary class]]) {
                enableThinkObj = body[@"chat_template_kwargs"][@"enable_thinking"];
            }
            if ([enableThinkObj isKindOfClass:[NSNumber class]]) {
                reqOpt.thinking = [enableThinkObj boolValue];
                reasoningEffort = reqOpt.thinking ? "high" : "off";
            }
            if ([body[@"reasoning_effort"] isKindOfClass:[NSString class]]) {
                std::string eff = toLowerAscii(trimAscii(fromNSString(body[@"reasoning_effort"])));
                if (eff == "off" || eff == "none") {
                    reqOpt.thinking = false;
                    reasoningEffort = "off";
                } else if (eff == "low" || eff == "high" || eff == "xhigh") {
                    reqOpt.thinking = true;
                    reasoningEffort = eff;
                } else if (eff == "medium") {
                    reqOpt.thinking = true;
                    reasoningEffort = "high";
                }
            }

            std::vector<std::string> stopSequences;
            if ([body[@"stop"] isKindOfClass:[NSString class]]) {
                std::string s = fromNSString(body[@"stop"]);
                if (!s.empty()) stopSequences.push_back(s);
            } else if ([body[@"stop"] isKindOfClass:[NSArray class]]) {
                for (id s in (NSArray *)body[@"stop"]) {
                    if ([s isKindOfClass:[NSString class]]) {
                        std::string v = fromNSString(s);
                        if (!v.empty()) stopSequences.push_back(v);
                        if (stopSequences.size() >= 8) break;
                    }
                }
            }

            const uint64_t seq = nextReqId.fetch_add(1);
            const std::string completionId = "chatcmpl-anees-" + std::to_string(seq);
            const std::string callIdPrefix = "call_anees_" + std::to_string(seq);
            const int64_t created = int64_t(std::time(nullptr));

            std::unique_lock<std::mutex> lock(engineMutex);
            if (stopFlag.load() || isPeerDisconnected(fd)) return;

            std::vector<int> promptTokens;
            try {
                promptTokens = formatChatTokens(session.tok, messages, tools, reqOpt.thinking, reasoningEffort);
            } catch (const std::exception &e) {
                sendErrorResponse(fd, 400, "Bad Request", e.what(), "invalid_request_error", cors);
                return;
            }

            const unsigned promptCount = unsigned(promptTokens.size());
            try {
                (void)ReplyBudget::capacity(session.o.ctx, promptCount, reqOpt.limit);
            } catch (const std::length_error &e) {
                sendErrorResponse(fd, 400, "Bad Request", e.what(), "context_length_exceeded", cors);
                return;
            }

            bool peerDead = false;
            auto sendSseChunk = [&](NSDictionary *chunk) {
                if (peerDead) return;
                std::string line = "data: " + toJson(chunk) + "\n\n";
                if (!sendAll(fd, line.data(), line.size())) peerDead = true;
            };

            if (stream) {
                std::ostringstream hdr;
                hdr << "HTTP/1.1 200 OK\r\n"
                    << "Content-Type: text/event-stream; charset=utf-8\r\n"
                    << "Cache-Control: no-cache\r\n"
                    << "Connection: close\r\n"
                    << "X-Accel-Buffering: no\r\n"
                    << cors
                    << "\r\n";
                std::string h = hdr.str();
                if (!sendAll(fd, h.data(), h.size())) return;
                // Initial role delta chunk (standard OpenAI SSE convention).
                sendSseChunk(@{
                    @"id": toNSString(completionId),
                    @"object": @"chat.completion.chunk",
                    @"created": @(created),
                    @"model": toNSString(reqModel),
                    @"choices": @[@{
                        @"index": @0,
                        @"delta": @{@"role": @"assistant"},
                        @"finish_reason": [NSNull null]
                    }]
                });
            }

            ResponseProcessor processor(reqOpt.thinking, tools != nil, stopSequences,
                                        extractToolParamTypes(tools), callIdPrefix);
            if (stream) {
                processor.onReasoning = [&](const std::string &delta) {
                    sendSseChunk(@{
                        @"id": toNSString(completionId),
                        @"object": @"chat.completion.chunk",
                        @"created": @(created),
                        @"model": toNSString(reqModel),
                        @"choices": @[@{
                            @"index": @0,
                            @"delta": @{@"reasoning_content": toNSString(delta)},
                            @"finish_reason": [NSNull null]
                        }]
                    });
                };
                processor.onContent = [&](const std::string &delta) {
                    sendSseChunk(@{
                        @"id": toNSString(completionId),
                        @"object": @"chat.completion.chunk",
                        @"created": @(created),
                        @"model": toNSString(reqModel),
                        @"choices": @[@{
                            @"index": @0,
                            @"delta": @{@"content": toNSString(delta)},
                            @"finish_reason": [NSNull null]
                        }]
                    });
                };
                processor.onToolCall = [&](const ParsedToolCall &tc, size_t idx) {
                    sendSseChunk(@{
                        @"id": toNSString(completionId),
                        @"object": @"chat.completion.chunk",
                        @"created": @(created),
                        @"model": toNSString(reqModel),
                        @"choices": @[@{
                            @"index": @0,
                            @"delta": @{
                                @"tool_calls": @[@{
                                    @"index": @(idx),
                                    @"id": toNSString(tc.id),
                                    @"type": @"function",
                                    @"function": @{
                                        @"name": toNSString(tc.name),
                                        @"arguments": toNSString(tc.argumentsJson)
                                    }
                                }]
                            },
                            @"finish_reason": [NSNull null]
                        }]
                    });
                };
            }

            session.emit = [&](int tokenId, const std::string &piece) {
                processor.accept(tokenId, piece);
            };
            session.stopNow = [&]() -> bool {
                return processor.hitStop;
            };
            session.cancelled = [&]() -> bool {
                if (stopFlag.load() || peerDead) return true;
                if (isPeerDisconnected(fd)) { peerDead = true; return true; }
                return false;
            };

            double t0 = now();
            unsigned cachedPrefix = 0;
            try {
                cachedPrefix = session.completeTokens(promptTokens, reqOpt);
            } catch (const Cancelled &) {
                std::cerr << "[openai] #" << seq << " cancelled by client after " << (now() - t0) << " s\n";
                return;
            } catch (const std::length_error &e) {
                if (!stream) sendErrorResponse(fd, 400, "Bad Request", e.what(), "context_length_exceeded", cors);
                return;
            } catch (const ResourcePause &e) {
                std::cerr << "[openai] #" << seq << " resource pause: " << e.what() << "\n";
                if (!stream) sendErrorResponse(fd, 503, "Service Unavailable", e.what(), "server_error", cors);
                return;
            } catch (const std::exception &e) {
                std::cerr << "[openai] #" << seq << " error: " << e.what() << "\n";
                if (!stream) sendErrorResponse(fd, 500, "Internal Server Error", e.what(), "server_error", cors);
                return;
            }

            processor.finish();
            if (peerDead) return;

            const unsigned completionCount = unsigned(session.stats.count);
            const char *finishReason = !processor.toolCalls.empty()
                ? "tool_calls"
                : (session.stats.truncated && !processor.hitStop ? "length" : "stop");

            NSDictionary *usage = @{
                @"prompt_tokens": @(promptCount),
                @"completion_tokens": @(completionCount),
                @"total_tokens": @(promptCount + completionCount),
                @"prompt_tokens_details": @{@"cached_tokens": @(cachedPrefix)}
            };

            if (stream) {
                sendSseChunk(@{
                    @"id": toNSString(completionId),
                    @"object": @"chat.completion.chunk",
                    @"created": @(created),
                    @"model": toNSString(reqModel),
                    @"choices": @[@{
                        @"index": @0,
                        @"delta": @{},
                        @"finish_reason": toNSString(finishReason)
                    }]
                });
                if (includeUsage) {
                    sendSseChunk(@{
                        @"id": toNSString(completionId),
                        @"object": @"chat.completion.chunk",
                        @"created": @(created),
                        @"model": toNSString(reqModel),
                        @"choices": @[],
                        @"usage": usage
                    });
                }
                const char *done = "data: [DONE]\n\n";
                sendAll(fd, done, std::strlen(done));
            } else {
                NSMutableDictionary *msg = [NSMutableDictionary dictionary];
                msg[@"role"] = @"assistant";
                if (!processor.fullContent.empty() || processor.toolCalls.empty()) {
                    msg[@"content"] = toNSString(processor.fullContent);
                } else {
                    msg[@"content"] = [NSNull null];
                }
                if (!processor.fullReasoning.empty()) {
                    msg[@"reasoning_content"] = toNSString(processor.fullReasoning);
                }
                if (!processor.toolCalls.empty()) {
                    NSMutableArray *tcs = [NSMutableArray arrayWithCapacity:processor.toolCalls.size()];
                    for (const auto &tc : processor.toolCalls) {
                        [tcs addObject:@{
                            @"id": toNSString(tc.id),
                            @"type": @"function",
                            @"function": @{
                                @"name": toNSString(tc.name),
                                @"arguments": toNSString(tc.argumentsJson)
                            }
                        }];
                    }
                    msg[@"tool_calls"] = tcs;
                }
                NSDictionary *resp = @{
                    @"id": toNSString(completionId),
                    @"object": @"chat.completion",
                    @"created": @(created),
                    @"model": toNSString(reqModel),
                    @"choices": @[@{
                        @"index": @0,
                        @"message": msg,
                        @"finish_reason": toNSString(finishReason)
                    }],
                    @"usage": usage
                };
                sendJsonResponse(fd, 200, "OK", toJson(resp), cors);
            }

            std::cerr << "[openai] #" << seq << " " << (stream ? "stream" : "sync")
                      << " | prompt " << promptCount << " (cached " << cachedPrefix << ")"
                      << " | out " << completionCount << " tok"
                      << " | " << session.stats.rate << " t/s"
                      << " | finish=" << finishReason
                      << " | " << (now() - t0) << " s\n";
        }
    }

    void handleClient(int fd) {
        @autoreleasepool {
            int one = 1;
            ::setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
            ::setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
            struct timeval rcvTo{};
            rcvTo.tv_sec = 30;
            ::setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rcvTo, sizeof(rcvTo));

            HttpRequest req;
            std::string err;
            if (!readHttpRequest(fd, req, err)) {
                ::close(fd);
                return;
            }
            const std::string cors = corsHeaders(req);

            if (req.method == "OPTIONS") {
                std::string resp = "HTTP/1.1 204 No Content\r\n" + cors +
                                   "Content-Length: 0\r\nConnection: close\r\n\r\n";
                sendAll(fd, resp.data(), resp.size());
                ::close(fd);
                return;
            }

            if (req.method == "GET" && (req.path == "/health" || req.path == "/")) {
                NSDictionary *payload = @{
                    @"status": @"ok",
                    @"model": toNSString(cfg.modelName),
                    @"quant": toNSString(quantName(session.e.config.quant)),
                    @"load_mode": toNSString(modeName(session.e.config.mode)),
                    @"context_window": @(session.o.ctx)
                };
                sendJsonResponse(fd, 200, "OK", toJson(payload), cors);
                ::close(fd);
                return;
            }

            if (!authorizeRequest(req, cfg.apiKey)) {
                sendErrorResponse(fd, 401, "Unauthorized",
                                  "Invalid or missing API key.", "authentication_error", cors);
                ::close(fd);
                return;
            }

            if (req.method == "GET" && (req.path == "/v1/models" || req.path == "/models")) {
                NSDictionary *payload = @{
                    @"object": @"list",
                    @"data": @[makeModelObject(cfg.modelName, createdAt, session.o.ctx)]
                };
                sendJsonResponse(fd, 200, "OK", toJson(payload), cors);
                ::close(fd);
                return;
            }

            if (req.method == "GET" &&
                (req.path == "/v1/models/" + cfg.modelName || req.path == "/models/" + cfg.modelName)) {
                sendJsonResponse(fd, 200, "OK", toJson(makeModelObject(cfg.modelName, createdAt, session.o.ctx)), cors);
                ::close(fd);
                return;
            }

            if (req.method == "POST" && (req.path == "/v1/chat/completions" || req.path == "/chat/completions")) {
                // Remove short receive timeout once the full request body is read.
                struct timeval noTo{};
                ::setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &noTo, sizeof(noTo));
                handleChatCompletions(fd, req, cors);
                ::close(fd);
                return;
            }

            sendErrorResponse(fd, 404, "Not Found", "Unknown endpoint: " + req.path, "invalid_request_error", cors);
            ::close(fd);
        }
    }

public:
    OpenAIServer(Session &s, ServerConfig c, Options opt)
        : session(s), cfg(std::move(c)), baseOptions(opt), createdAt(int64_t(std::time(nullptr))) {}

    void stop() {
        stopFlag.store(true);
        if (listenFd >= 0) {
            int fd = listenFd;
            listenFd = -1;
            ::shutdown(fd, SHUT_RDWR);
            ::close(fd);
        }
    }

    int run() {
        std::signal(SIGPIPE, SIG_IGN);
        listenFd = ::socket(AF_INET, SOCK_STREAM, 0);
        if (listenFd < 0) throw std::runtime_error("Failed to create TCP socket");
        int one = 1;
        ::setsockopt(listenFd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));

        struct sockaddr_in addr{};
        addr.sin_family = AF_INET;
        addr.sin_port = htons(cfg.port);
        if (::inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr) != 1) {
            ::close(listenFd);
            throw std::runtime_error("Failed to bind 127.0.0.1");
        }
        if (::bind(listenFd, reinterpret_cast<struct sockaddr *>(&addr), sizeof(addr)) < 0) {
            int e = errno;
            ::close(listenFd);
            throw std::runtime_error("Failed to bind 127.0.0.1:" + std::to_string(cfg.port) +
                                     " (" + std::strerror(e) + ")");
        }
        if (::listen(listenFd, 16) < 0) {
            ::close(listenFd);
            throw std::runtime_error("Failed to listen on TCP socket");
        }

        std::cerr << "OpenAI-compatible API ready on http://127.0.0.1:" << cfg.port << "/v1"
                  << " | model=" << cfg.modelName
                  << " | auth=" << (cfg.apiKey.empty() ? "none" : "api-key")
                  << " | ctx=" << session.o.ctx
                  << " | think=" << (baseOptions.thinking ? "on" : "off")
                  << "\n" << std::flush;

        while (!stopFlag.load()) {
            struct sockaddr_in peer{};
            socklen_t peerLen = sizeof(peer);
            int clientFd = ::accept(listenFd, reinterpret_cast<struct sockaddr *>(&peer), &peerLen);
            if (clientFd < 0) {
                if (errno == EINTR) continue;
                if (stopFlag.load()) break;
                continue;
            }
            std::thread([this, clientFd]() { handleClient(clientFd); }).detach();
        }
        return 0;
    }
};

} // namespace openai
} // namespace q4
