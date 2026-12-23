#pragma once
#include "tokenizer.h"
#include <algorithm>

// This is per turn. Speculative predictions must never change the phase.
// Report the delimiter like any other token so it also enters the model's
// KV, recurrent state and replay history, including on a draft mismatch.
namespace q4 {
// For one-shot clients such as Codex. Match special IDs, not string contents.
// Ordinary code samples can contain literal tags, even across token boundaries.
struct FinalAnswer {
    bool reasoning;
    std::string bytes;
    explicit FinalAnswer(bool think):reasoning(think){}
    void accept(int id,const std::string &piece){
        if(Tokenizer::startsThinking(id)){
            if(reasoning) throw std::runtime_error("Unexpected nested reasoning marker");
            reasoning=true;
        }else if(Tokenizer::endsThinking(id)){
            reasoning=false;
        }else if(!reasoning) bytes+=piece;
    }
    const std::string &result() const {
        if(reasoning || bytes.find_first_not_of(" \t\n\r\v\f")==std::string::npos)
            throw std::runtime_error("No final answer was generated");
        return bytes;
    }
};

struct ReplyBudget {
    enum class Switch { Natural, Limit, Requested, EarlyStop };
    static constexpr unsigned defaultReasoning=2048;
    const bool enabled;
    const unsigned allowance;
    bool reasoning,hasText=false;
    unsigned used=0;
    Switch reason=Switch::Natural;

    // The prompt count includes the entire existing conversation and the
    // tokenized template. Only an explicit --tokens sets a smaller limit.
    static unsigned capacity(unsigned context,size_t prompt,unsigned limit=0) {
        if(prompt>=context) throw std::length_error("Context full. Shorten this message or start a new chat.");
        const unsigned remaining=context-unsigned(prompt);
        return limit?std::min(limit,remaining):remaining;
    }
    static unsigned budget(unsigned cap,unsigned requested) {
        // Reserve the closing token and at least as much room for the
        // answer as for reasoning, even near the end of a conversation.
        return cap>1 ? std::min(requested,(cap-1)/2) : 0;
    }
    ReplyBudget(bool think,unsigned cap,unsigned requested):
        enabled(think),allowance(think?budget(cap,requested):0),reasoning(think){
        if(think && cap<2) throw std::length_error("Think needs room for a boundary and an answer. Increase the token limit or start a new chat.");
    }
    template<class Draw>
    int choose(float *logits,bool requested,Draw draw){
        if(!enabled) return draw();
        if(!reasoning){
            Tokenizer::maskAnswerControls(logits,!hasText);
            return draw();
        }
        if(requested || used>=allowance){
            reason=requested?Switch::Requested:Switch::Limit;
            return Tokenizer::thinkingEndToken();
        }
        int id=draw();
        if(!Tokenizer::stop(id)) return id;
        reason=Switch::EarlyStop;
        return Tokenizer::thinkingEndToken();
    }
    void accept(int token,const std::string &piece){
        if(!enabled) return;
        if(reasoning){
            if(Tokenizer::endsThinking(token)) reasoning=false;
            else ++used;
        } else if(!hasText && piece.find_first_not_of(" \t\r\n\f\v")!=std::string::npos) hasText=true;
    }
};
}
