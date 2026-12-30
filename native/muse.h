#pragma once
#include "chat.h"
#include <llama.h>
#include <memory>

namespace q4 {
using MuseModel=std::unique_ptr<llama_model,decltype(&llama_model_free)>;
// Muse and Gemma share one llama.cpp backend. Report only its errors.
inline void startLlama(){
    static const bool initialized=[]{
        llama_log_set([](ggml_log_level level,const char *line,void *){
            if(level==GGML_LOG_LEVEL_ERROR) fputs(line,stderr);
        },nullptr);
        llama_backend_init();
        return true;
    }();
    (void)initialized;
}

// The three pinned Glimmer GGUFs have identical role IDs and BPE rules.
// Tokenize untrusted content without parsing special tokens, including text
// from files, saved facts, wiki passages and web results.
struct MuseTokenizer final : Tokenizer {
    static constexpr int bos=200000,eos=200001,eom=200007,eot=200008,start=200022,message=200023;
    static constexpr int vocabSize=202048;
    MuseModel metadata{nullptr,llama_model_free};
    const llama_vocab *vocab;
    string identity;
    explicit MuseTokenizer(const char *path,string note):identity(std::move(note)){
        startLlama();
        auto params=llama_model_default_params();
        params.vocab_only=true;
        metadata.reset(llama_model_load_from_file(path,params));
        if(!metadata) throw runtime_error("Cannot read the Muse Glimmer vocabulary.");
        vocab=llama_model_get_vocab(metadata.get());
        if(llama_vocab_n_tokens(vocab)!=vocabSize || llama_vocab_bos(vocab)!=bos ||
           llama_vocab_eos(vocab)!=eos || llama_vocab_eot(vocab)!=eot ||
           piece(start)!="<|start|>" || piece(message)!="<|message|>" || piece(eom)!="<|eom|>")
            throw runtime_error("Incompatible Muse Glimmer tokenizer.");
    }
    void setSystemNote(const std::string & note) override { identity = note; }
    vector<int> encode(const string &input) const override {
        // Some Glimmer role markers are user-defined pieces even when
        // parse_special is off. Apply the text escapes from the GGUF template.
        string text;
        text.reserve(input.size());
        for(size_t i=0;i<input.size();++i){
            text+=input[i];
            if(input[i]=='<' && (input.compare(i,2,"<|")==0 || input.compare(i,7,"<image>")==0 ||
                                  input.compare(i,7,"<video>")==0)) text+=' ';
        }
        if(text.size()>=INT32_MAX) throw std::length_error("Text is too large.");
        vector<int> out(text.size()+1);
        int n=llama_tokenize(vocab,text.data(),int(text.size()),out.data(),int(out.size()),false,false);
        if(n<0) throw runtime_error("Failed to tokenize Muse input.");
        out.resize(n);
        for(int id:out) if(id<0 || id>=bos) throw runtime_error("Unexpected control token in Muse input.");
        return out;
    }
    string piece(int id) const override {
        string bytes(64,'\0');
        int n=llama_token_to_piece(vocab,id,bytes.data(),int(bytes.size()),0,true);
        if(n<0){
            bytes.resize(-n);
            n=llama_token_to_piece(vocab,id,bytes.data(),int(bytes.size()),0,true);
        }
        if(n<0) throw runtime_error("Cannot decode a Muse token.");
        bytes.resize(n);
        return bytes;
    }
    void append(vector<int> &out,const string &s) const {
        auto ids=encode(s);
        out.insert(out.end(),ids.begin(),ids.end());
    }
    void role(vector<int> &out,const char *name) const {
        out.push_back(start);
        append(out,name);
        out.push_back(message);
    }
    // Use the text-only, no-tools form of Glimmer's recipient template.
    // Preselect the recipient so Think off starts directly in the answer.
    vector<int> turn(const string &user,bool first,bool think,const vector<int> &prefix={},
                     unsigned *prefixAt=nullptr) const override {
        vector<int> out;
        if(first){
            out.push_back(bos);
            role(out,"system");
            append(out,"You are an open source large language model trained by Meta Superintelligence Labs\n\n"
                "Knowledge cutoff: 2026-02-28.\n\n"+identity+"\n\nReasoning strength: "+(think?"512":"8")+
                ".\n\nUse the appropriate recipient for each message:\n\n"
                "- \"self\": private reasoning and tool planning.\n"
                "- \"user\": messages that end the assistant turn.\n\n# Valid recipients: \"self\", \"user\".");
        }
        out.push_back(eot);
        role(out,"user");
        if(prefixAt) *prefixAt=unsigned(out.size());
        out.insert(out.end(),prefix.begin(),prefix.end());
        append(out,user);
        out.push_back(eot);
        role(out,think?"assistant to=self":"assistant to=user");
        return out;
    }
};

struct MuseSession final : ChatSession {
    const ModelConfig config;
    const string path;
    vector<int> answerHeader{MuseTokenizer::eom};
    MuseModel model{nullptr,llama_model_free};
    std::unique_ptr<llama_context,decltype(&llama_free)> ctx{nullptr,llama_free};
    std::unique_ptr<llama_batch_ext,decltype(&llama_batch_ext_free)> batch{nullptr,llama_batch_ext_free};
    MuseSession(ModelConfig choice,MuseTokenizer &tokenizer,Options options):
        ChatSession(tokenizer,options),config(choice),path(choice.museFile().file.path){
        tokenizer.role(answerHeader,"assistant to=user");
    }
    bool loaded() const override {return bool(model);}
    void releaseWeights() override {batch.reset(); ctx.reset(); model.reset(); pos=0;}
    void clear() {
        if(ctx) llama_memory_clear(llama_get_memory(ctx.get()),true);
        tokens.clear();
        pos=0;
    }
    bool endsReasoning(int id) const override {return id==MuseTokenizer::message;}
    void checkMemory(bool loading) const {
        checkPressure();
        if(config.streamed()) return;
        HotBudget vm;
        vm.update(true,0);
        if(vm.level!=1 || vm.headroom<ModelConfig::GiB/(loading?1:2))
            throw ResourcePause("Memory pressure interrupted Muse Glimmer. Close other apps or use Hybrid.");
    }
    // Metal pins even file-backed weights during inference. Leave room for
    // the Q8_0 KV cache, compute buffers and other GPU work on the Mac.
    static constexpr int blocks=52;
    static int perfThreads(){
        int pcores=0;
        size_t len=sizeof(pcores);
        if(sysctlbyname("hw.perflevel0.physicalcpu",&pcores,&len,nullptr,0)==0 && pcores>0)
            return std::clamp(pcores,1,16);
        int n=int(NSProcessInfo.processInfo.activeProcessorCount);
        return std::clamp(n>1?n/2:1,1,8);
    }
    static int gpuLayers(const MuseFile &file,uint64_t recommended,uint64_t allocated){
        constexpr uint64_t reserve=2355*HotBudget::MiB;
        if(allocated>=recommended || recommended-allocated<=reserve) return 0;
        const uint64_t budget=recommended-allocated-reserve;
        const uint64_t weights=file.file.size-file.file.header;
        if(budget>=weights) return blocks+1;
        // llama.cpp offloads the output first, then blocks from the end.
        // Count all non-block tensors conservatively and estimate block size
        // from this quantization's GGUF layout.
        if(budget<file.firstBlock) return 0;
        return 1+int((budget-file.firstBlock)*blocks/(weights-file.firstBlock));
    }
    void resume(){
        if(loaded()) return;
        Engine::checkPreload(config,false);
        auto params=llama_model_default_params();
        auto device=MTLCreateSystemDefaultDevice();
        params.n_gpu_layers=gpuLayers(config.museFile(),device.recommendedMaxWorkingSetSize,device.currentAllocatedSize);
        if(!params.n_gpu_layers){
            params.split_mode=LLAMA_SPLIT_MODE_NONE;
            params.main_gpu=-1;
        }
        // Keep large CPU offloads file-backed in Hybrid, but allow ARM repacking
        // when only a few blocks spill to CPU.
        if(config.streamed() && params.n_gpu_layers<blocks-7) params.use_extra_bufts=false;
        params.load_mode=config.streamed()?LLAMA_LOAD_MODE_MMAP:LLAMA_LOAD_MODE_NONE;
        // The private llama build marks the three non-block tensors lazy.
        params.lazy_mode=config.mode==LoadMode::Core?LLAMA_LAZY_MODE_ON:LLAMA_LAZY_MODE_OFF;
        struct Progress { MuseSession *session; std::exception_ptr error; } state{this,{}};
        params.progress_callback_user_data=&state;
        params.progress_callback=[](float value,void *data){
            auto &p=*static_cast<Progress *>(data);
            auto &s=*p.session;
            try {
                if(s.cancelled()) throw Cancelled();
                s.checkMemory(true);
                if(s.onLoad && !s.config.streamed()){
                    auto total=s.config.preloadBytes();
                    s.onLoad(size_t(value*double(total)),total);
                }
                return true;
            }catch(...){ p.error=std::current_exception(); return false; }
        };
        model.reset(llama_model_load_from_file(path.c_str(),params));
        if(state.error) std::rethrow_exception(state.error);
        if(!model) throw runtime_error("Could not load Muse Glimmer. Check the GGUF file and available memory.");
        if(cancelled()) throw Cancelled();
        auto c=llama_context_default_params();
        c.n_ctx=o.ctx;
        c.n_batch=c.n_ubatch=256;
        c.n_outputs_max_per_seq=16; // Support n-gram lookup verification batches.
        c.n_threads=c.n_threads_batch=perfThreads();
        c.swa_full=false; // Only the global attention layers need all 32,768 positions.
        c.op_offload=false; // Don't copy CPU weights back to Metal for large prompt batches.
        c.flash_attn_type=LLAMA_FLASH_ATTN_TYPE_ENABLED;
        c.type_k=GGML_TYPE_Q8_0;
        c.type_v=GGML_TYPE_Q8_0;
        ctx.reset(llama_init_from_model(model.get(),c));
        if(!ctx) throw ResourcePause("Cannot allocate the Muse context. Close other apps and try Hybrid.");
        batch.reset(llama_batch_ext_init(ctx.get()));
        if(!batch) throw runtime_error("Cannot allocate the Muse input batch.");
    }
    void decode(unsigned n,bool allLogits=false){
        checkMemory(false);
        llama_batch_ext_clear(batch.get());
        for(unsigned i=0;i<n;++i){
            llama_pos index=pos+i;
            if(llama_batch_ext_add_token(batch.get(),0,tokens[index])!=int(i) ||
               !llama_batch_ext_set_pos(batch.get(),i,&index) ||
               !llama_batch_ext_set_output_logits(batch.get(),i,allLogits || i+1==n))
                throw runtime_error("Cannot prepare the Muse input batch.");
        }
        const int status=llama_process(ctx.get(),LLAMA_PROCESS_TYPE_DECODE,batch.get());
        if(status==1) throw std::length_error("Muse Glimmer ran out of context space. Start a new chat.");
        if(status==-2) throw ResourcePause("Muse Glimmer could not allocate memory. Close other apps or choose a smaller format.");
        if(status==-3) throw runtime_error("Muse Glimmer inference failed. Close memory-intensive apps and retry, or choose a smaller format.");
        if(status) throw runtime_error("Muse Glimmer could not process this message (code "+std::to_string(status)+").");
        pos+=n;
    }
    vector<int> lookupDraft(unsigned maxCount) const {
        if(!o.lookup || !maxCount || tokens.size()<5) return {};
        const unsigned end=unsigned(tokens.size());
        auto matchLen=[&](unsigned k,unsigned cap)->vector<int> {
            if(end<=k || !cap) return {};
            for(int j=int(end)-1;j>=int(k);--j){
                if(tokens[j-1]!=tokens.back() || memcmp(tokens.data()+j-k,tokens.data()+end-k,k*4)) continue;
                unsigned n=std::min(cap,end-unsigned(j));
                vector<int> out;
                out.reserve(n);
                for(unsigned i=0;i<n;++i){
                    int t=tokens[j+i];
                    if(t<0 || t>=MuseTokenizer::bos) break;
                    out.push_back(t);
                }
                if(!out.empty()) return out;
            }
            return {};
        };
        if(auto v=matchLen(8,std::min(maxCount,6u)); !v.empty()) return v;
        if(auto v=matchLen(6,std::min(maxCount,5u)); !v.empty()) return v;
        return matchLen(4,std::min(maxCount,4u));
    }
    int sampleAt(llama_sampler *sampler,int idx,bool thinking,bool hasText) const {
        float *scores=llama_get_logits_ith(ctx.get(),idx);
        if(!scores) throw runtime_error("Missing Muse token probabilities.");
        // No tools or other recipients are available in this app.
        for(int i=MuseTokenizer::bos;i<MuseTokenizer::vocabSize;++i){
            if((thinking || hasText) && (i==MuseTokenizer::eot || i==MuseTokenizer::eom || i==MuseTokenizer::eos)) continue;
            scores[i]=-std::numeric_limits<float>::infinity();
        }
        int id=llama_sampler_sample(sampler,ctx.get(),idx);
        if(id<0 || id>=MuseTokenizer::vocabSize) throw runtime_error("Invalid Muse token.");
        return id;
    }
    void turn(const string &user,const vector<int> &prefix={},const vector<Visual> &added={}) override {
        if(!added.empty()) throw runtime_error("Select Qwen4 to use images and video.");
        auto before=tokens.size();
        auto input=tok.turn(user,before==0,o.thinking,prefix);
        const unsigned cap=ReplyBudget::capacity(o.ctx,before+input.size(),o.limit);
        const unsigned overhead=o.thinking?unsigned(answerHeader.size()):0;
        if(cap<=overhead) throw std::length_error("Think needs more room. Start a new chat.");
        const unsigned allowance=o.thinking?std::min(o.thinkBudget,(cap-overhead)/2):0;
        try {
            tokens.insert(tokens.end(),input.begin(),input.end());
            generate(cap,allowance);
            if((config.streamed() && !o.keepWarm) || stats.stopped) releaseWeights();
        }catch(...){
            tokens.resize(before);
            releaseWeights();
            throw;
        }
    }
    void generate(unsigned cap,unsigned allowance){
        const unsigned prompt=unsigned(tokens.size());
        if(onBegin) onBegin(prompt,cap,allowance);
        resume();
        const unsigned previous=pos;
        while(pos<prompt){
            if(cancelled()) throw Cancelled();
            decode(std::min(256u,prompt-pos));
            if(onPrefill && pos<prompt) onPrefill(pos-previous,prompt-previous);
        }
        if(cancelled()) throw Cancelled();
        std::unique_ptr<llama_sampler,decltype(&llama_sampler_free)> sampler(
            llama_sampler_chain_init(llama_sampler_chain_default_params()),llama_sampler_free);
        if(o.greedy) llama_sampler_chain_add(sampler.get(),llama_sampler_init_greedy());
        else {
            llama_sampler_chain_add(sampler.get(),llama_sampler_init_top_k(64));
            llama_sampler_chain_add(sampler.get(),llama_sampler_init_top_p(.95f,1));
            llama_sampler_chain_add(sampler.get(),llama_sampler_init_dist(o.seed+prompt));
        }
        bool thinking=o.thinking,hasText=false;
        unsigned used=0;
        auto reason=ReplyBudget::Switch::Natural;
        auto nextId=[&](int idx){
            const bool requested=thinking && answerNow();
            const bool forced=thinking && (requested || used>=allowance);
            return forced ? MuseTokenizer::eom : sampleAt(sampler.get(),idx,thinking,hasText);
        };
        auto emitRegular=[&](int id){
            auto piece=tok.piece(id);
            if(thinking) ++used;
            else if(piece.find_first_not_of(" \t\r\n")!=string::npos) hasText=true;
            emit(id,piece);
        };
        double begin=now();
        int id=nextId(-1);
        while(tokens.size()-prompt<cap){
            if(id>=MuseTokenizer::bos){
                if(!thinking) break;
                const bool requested=answerNow();
                const bool forced=requested || used>=allowance;
                if(forced) reason=requested?ReplyBudget::Switch::Requested:ReplyBudget::Switch::Limit;
                else if(id!=MuseTokenizer::eom) reason=ReplyBudget::Switch::EarlyStop;
                // Keep the complete recipient transition in accepted history,
                // even when interrupted immediately after leaving reasoning.
                for(int t:answerHeader){ tokens.push_back(t); emit(t,{}); }
                thinking=false;
            }else{
                tokens.push_back(id);
                emitRegular(id);
            }
            if(cancelled() || tokens.size()-prompt>=cap) break;
            const unsigned pending=unsigned(tokens.size())-pos;
            vector<int> draft;
            if(pending==1 && (!thinking || !answerNow())){
                const unsigned remain=cap-unsigned(tokens.size()-prompt);
                unsigned room=remain>1?std::min(6u,remain-1):0u;
                if(thinking) room=std::min(room,allowance>used+1?allowance-used-1:0u);
                draft=lookupDraft(room);
            }
            if(draft.empty()){
                decode(pending);
                if(cancelled()) break;
                id=nextId(-1);
                continue;
            }
            const unsigned basePos=pos, k=unsigned(draft.size());
            tokens.insert(tokens.end(),draft.begin(),draft.end());
            decode(1+k,true);
            if(cancelled()){
                tokens.resize(basePos+1);
                llama_memory_seq_rm(llama_get_memory(ctx.get()),0,llama_pos(basePos+1),-1);
                pos=basePos+1;
                break;
            }
            unsigned matched=0;
            bool diverged=false;
            for(unsigned i=0;i<k;++i){
                int got=nextId(int(i));
                if(got==draft[i] && got<MuseTokenizer::bos){
                    emitRegular(got);
                    ++matched;
                }else{
                    tokens.resize(basePos+1+matched);
                    if(!llama_memory_seq_rm(llama_get_memory(ctx.get()),0,llama_pos(basePos+1+matched),-1))
                        throw runtime_error("Cannot roll back Muse speculative KV cache.");
                    pos=basePos+1+matched;
                    id=got;
                    diverged=true;
                    break;
                }
            }
            if(!diverged){
                if(cancelled() || tokens.size()-prompt>=cap) break;
                id=nextId(int(k));
            }
        }
        const size_t count=tokens.size()-prompt;
        double elapsed=now()-begin;
        stats={count,tokens.size(),elapsed>0?count/elapsed:0,count==cap,cancelled(),used,reason};
    }
};
} // namespace q4
