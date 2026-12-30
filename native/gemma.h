#pragma once
#include "muse.h"
#include <mtmd.h>
#import <Accelerate/Accelerate.h>

namespace q4 {
// Gemma 4 E4B reads text and pictures. Its turn format and special tokens
// follow the chat template in the pinned GGUF.
struct GemmaTokenizer final : Tokenizer {
    static constexpr int eos=1,bos=2,think=98,channelStart=100,channelEnd=101,turnStart=105,turnEnd=106;
    static constexpr int imageStart=255999,image=258880,imageEnd=258882,vocabSize=262144;
    MuseModel metadata{nullptr,llama_model_free};
    const llama_vocab *vocab;
    string identity;
    vector<int> controls;
    vector<char> isControl;
    vector<string> markers;
    explicit GemmaTokenizer(const char *path,string note):identity(std::move(note)){
        startLlama();
        auto params=llama_model_default_params();
        params.vocab_only=true;
        metadata.reset(llama_model_load_from_file(path,params));
        if(!metadata) throw runtime_error("Cannot read the Gemma 4 vocabulary.");
        vocab=llama_model_get_vocab(metadata.get());
        if(llama_vocab_n_tokens(vocab)!=vocabSize || llama_vocab_bos(vocab)!=bos ||
           piece(turnStart)!="<|turn>" || piece(turnEnd)!="<turn|>" || piece(think)!="<|think|>" ||
           piece(channelStart)!="<|channel>" || piece(channelEnd)!="<channel|>" ||
           piece(imageStart)!="<|image>" || piece(image)!="<|image|>" || piece(imageEnd)!="<image|>")
            throw runtime_error("Incompatible Gemma 4 tokenizer.");
        isControl.resize(vocabSize);
        for(int id=0;id<vocabSize;++id){
            const string s=piece(id);
            const bool marker=s.size()>3 && s.front()=='<' && s.back()=='>' &&
                (s[1]=='|' || s[s.size()-2]=='|');
            if(marker) markers.push_back(s);
            if(marker || llama_vocab_is_control(vocab,id) || llama_vocab_is_eog(vocab,id)){
                isControl[id]=1;
                controls.push_back(id);
            }
        }
    }
    void setSystemNote(const string &note) override {identity=note;}
    bool control(int id) const {return id<0 || id>=vocabSize || isControl[id];}
    // Files, web results, screen labels and user text must stay ordinary text.
    // Split a literal role marker, which the vocabulary may match by itself.
    vector<int> encode(const string &input) const override {
        string text;
        text.reserve(input.size());
        for(size_t i=0;i<input.size();++i){
            text+=input[i];
            if(input[i]!='<') continue;
            for(const auto &m:markers) if(!input.compare(i,m.size(),m)){text+=' '; break;}
        }
        if(text.empty()) return {};
        if(text.size()>=INT32_MAX) throw std::length_error("Text is too large.");
        vector<int> out(text.size()+1);
        int n=llama_tokenize(vocab,text.data(),int(text.size()),out.data(),int(out.size()),false,false);
        if(n<0) throw runtime_error("Failed to tokenize Gemma input.");
        out.resize(n);
        for(int id:out) if(control(id)) throw runtime_error("Unexpected control token in Gemma input.");
        return out;
    }
    string piece(int id) const override {
        string bytes(64,'\0');
        int n=llama_token_to_piece(vocab,id,bytes.data(),int(bytes.size()),0,true);
        if(n<0){
            bytes.resize(-n);
            n=llama_token_to_piece(vocab,id,bytes.data(),int(bytes.size()),0,true);
        }
        if(n<0) throw runtime_error("Cannot decode a Gemma token.");
        bytes.resize(n);
        return bytes;
    }
    vector<int> turn(const string &user,bool first,bool thinking,const vector<int> &prefix={},
                     unsigned *prefixAt=nullptr) const override {
        vector<int> out;
        auto append=[&](const string &s){
            auto ids=encode(s);
            out.insert(out.end(),ids.begin(),ids.end());
        };
        if(first){
            out={bos,turnStart};
            append("system\n");
            if(thinking){out.push_back(think); append("\n");}
            append(identity);
        }
        // The previous reply leaves its stop token out of the cache.
        out.push_back(turnEnd);
        append("\n");
        out.push_back(turnStart);
        append("user\n");
        if(prefixAt) *prefixAt=unsigned(out.size());
        out.insert(out.end(),prefix.begin(),prefix.end());
        append(user);
        out.push_back(turnEnd);
        append("\n");
        out.push_back(turnStart);
        append("model\n");
        // Open the reasoning channel here, so that only its end is a control
        // token in the reply.
        if(thinking){out.push_back(channelStart); append("thought\n");}
        return out;
    }
};

struct GemmaSession final : ChatSession {
    static constexpr unsigned promptBatch=512,maxDraft=8,imageTokens=560;
    const ModelConfig config;
    GemmaTokenizer &gemma;
    MuseModel model{nullptr,llama_model_free},draftModel{nullptr,llama_model_free};
    using Context=std::unique_ptr<llama_context,decltype(&llama_free)>;
    using Batch=std::unique_ptr<llama_batch_ext,decltype(&llama_batch_ext_free)>;
    Context ctx{nullptr,llama_free},draftCtx{nullptr,llama_free};
    Batch batch{nullptr,llama_batch_ext_free},draftBatch{nullptr,llama_batch_ext_free};
    std::unique_ptr<mtmd_context,decltype(&mtmd_free)> vision{nullptr,mtmd_free};
    vector<Visual> visuals;     // Pictures in `tokens`, by absolute position.
    vector<int> held;           // The tokens in the KV cache.
    vector<Visual> heldVisuals; // The pictures in the KV cache.
    vector<float> state;        // Target state that seeds the draft head.
    std::mt19937 rng;
    unsigned mtpDraft=5;
    float mtpConfidence=.5f;
    size_t drafted=0,accepted=0,reused=0;
    GemmaSession(ModelConfig choice,GemmaTokenizer &tokenizer,Options options):
        ChatSession(tokenizer,options),config(choice),gemma(tokenizer),rng(options.seed){}
    ~GemmaSession() override {releaseWeights();}
    bool loaded() const override {return bool(ctx);}
    bool endsReasoning(int id) const override {return id==GemmaTokenizer::channelEnd;}
    void releaseWeights() override {
        vision.reset();
        // The draft context reads the target's cache. Free it first.
        draftBatch.reset(); draftCtx.reset(); draftModel.reset();
        batch.reset(); ctx.reset(); model.reset();
        held.clear(); heldVisuals.clear(); state.clear();
        pos=0;
    }
    // Continue from other accepted tokens. The cache stays, and the next
    // turn reuses the longest prefix that both have in common.
    void restart(vector<int> prior={}){
        tokens=std::move(prior);
        tokens.reserve(o.ctx);
        visuals.clear();
        rng.seed(o.seed);
    }
    void checkMemory(bool loading) const {
        checkPressure();
        if(config.streamed()) return;
        HotBudget vm;
        vm.update(true,0);
        if(vm.level!=1 || vm.headroom<ModelConfig::GiB/(loading?1:2))
            throw ResourcePause("Memory pressure interrupted Gemma 4. Close other apps or use Hybrid.");
    }
    void resume(){
        if(loaded()) return;
        Engine::checkPreload(config,false);
        auto params=llama_model_default_params();
        auto device=MTLCreateSystemDefaultDevice();
        const uint64_t room=device.recommendedMaxWorkingSetSize,used=device.currentAllocatedSize;
        const bool fits=room>used && room-used>gemmaModel.size-gemmaTableBytes+ModelConfig::GiB;
        params.n_gpu_layers=fits?-1:0;
        if(!fits){params.split_mode=LLAMA_SPLIT_MODE_NONE; params.main_gpu=-1;}
        params.load_mode=config.streamed()?LLAMA_LOAD_MODE_MMAP:LLAMA_LOAD_MODE_NONE;
        // Read rows of the per-layer embedding table on demand, except in Full.
        params.lazy_mode=config.mode==LoadMode::Full?LLAMA_LAZY_MODE_OFF:LLAMA_LAZY_MODE_ON;
        struct Progress { GemmaSession *session; std::exception_ptr error; } progress{this,{}};
        params.progress_callback_user_data=&progress;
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
            }catch(...){p.error=std::current_exception(); return false;}
        };
        try {
            model.reset(llama_model_load_from_file(gemmaModel.path,params));
            if(progress.error) std::rethrow_exception(progress.error);
            if(!model) throw runtime_error("Could not load Gemma 4. Check the GGUF file and available memory.");
            auto c=llama_context_default_params();
            c.n_ctx=o.ctx;
            c.n_batch=c.n_ubatch=promptBatch;
            c.n_outputs_max=c.n_outputs_max_per_seq=maxDraft+1;
            c.n_threads=c.n_threads_batch=MuseSession::perfThreads();
            // Short Voice contexts can rewind to any shared prefix. A full chat
            // keeps just the sliding window for the local attention layers.
            c.swa_full=o.ctx<=8192;
            c.op_offload=false;
            c.flash_attn_type=LLAMA_FLASH_ATTN_TYPE_ENABLED;
            ctx.reset(llama_init_from_model(model.get(),c));
            if(!ctx) throw ResourcePause("Cannot allocate the Gemma context. Close other apps and try Hybrid.");
            batch.reset(llama_batch_ext_init(ctx.get()));
            if(!batch) throw runtime_error("Cannot allocate the Gemma input batch.");
            if(o.lookup && fits) resumeDraft(c);
        }catch(...){releaseWeights(); throw;}
    }
    // The draft head has no cache of its own. It continues from the target's
    // last state and proposes tokens that the target then verifies together.
    void resumeDraft(llama_context_params c){
        auto params=llama_model_default_params();
        params.n_gpu_layers=-1;
        draftModel.reset(llama_model_load_from_file(gemmaDraft.path,params));
        if(!draftModel) throw runtime_error("Could not load the Gemma 4 draft head.");
        c.ctx_type=LLAMA_CONTEXT_TYPE_MTP;
        c.ctx_other=ctx.get();
        c.n_outputs_max=c.n_outputs_max_per_seq=1;
        draftCtx.reset(llama_init_from_model(draftModel.get(),c));
        if(!draftCtx || llama_model_n_embd_out(draftModel.get())!=llama_model_n_embd_out(model.get()))
            throw runtime_error("Cannot allocate the Gemma draft context.");
        draftBatch.reset(llama_batch_ext_init(draftCtx.get()));
        if(!draftBatch) throw runtime_error("Cannot allocate the Gemma draft batch.");
        llama_set_embeddings_nextn(ctx.get(),true,true);
        llama_set_embeddings_nextn(draftCtx.get(),true,true);
    }
    Visual project(const vector<unsigned char> &rgb,unsigned width,unsigned height,const std::function<bool()> &stop){
        if(!width || !height || rgb.size()!=size_t(width)*height*3) throw runtime_error("Invalid vision frame size.");
        resume(); // The projector needs the language model's dimensions.
        if(!vision){
            mtmd_log_set([](ggml_log_level level,const char *line,void *){
                if(level==GGML_LOG_LEVEL_ERROR) fputs(line,stderr);
            },nullptr);
            auto p=mtmd_context_params_default();
            p.use_gpu=true;
            p.print_timings=false;
            p.warmup=false;
            p.n_threads=MuseSession::perfThreads();
            p.image_max_tokens=imageTokens;
            vision.reset(mtmd_init_from_file(gemmaVision.path,model.get(),p));
            if(!vision || !mtmd_support_vision(vision.get())) throw runtime_error("Could not load the Gemma 4 vision projector.");
        }
        if(stop()) throw Cancelled();
        std::unique_ptr<mtmd_bitmap,decltype(&mtmd_bitmap_free)> bitmap(mtmd_bitmap_init(width,height,rgb.data()),mtmd_bitmap_free);
        std::unique_ptr<mtmd_input_chunks,decltype(&mtmd_input_chunks_free)> chunks(mtmd_input_chunks_init(),mtmd_input_chunks_free);
        const char *marker=mtmd_default_marker();
        mtmd_input_text text{marker,strlen(marker),false,true};
        const mtmd_bitmap *list[]={bitmap.get()};
        if(!bitmap || !chunks || mtmd_tokenize(vision.get(),chunks.get(),&text,list,1))
            throw runtime_error("Could not prepare the picture for Gemma 4.");
        for(size_t i=0;i<mtmd_input_chunks_size(chunks.get());++i){
            auto chunk=mtmd_input_chunks_get(chunks.get(),i);
            if(mtmd_input_chunk_get_type(chunk)!=MTMD_INPUT_CHUNK_TYPE_IMAGE) continue;
            const unsigned count=unsigned(mtmd_input_chunk_get_n_tokens(chunk));
            if(!count || count>imageTokens || mtmd_encode_chunk(vision.get(),chunk))
                throw runtime_error("Could not read the picture with Gemma 4.");
            if(stop()) throw Cancelled();
            const size_t bytes=size_t(count)*llama_model_n_embd_inp(model.get())*sizeof(float);
            return {0,count,1,[NSData dataWithBytes:mtmd_get_output_embd(vision.get()) length:bytes]};
        }
        throw runtime_error("Gemma 4 returned no picture features.");
    }
    void process(unsigned n){
        const int status=llama_process(ctx.get(),LLAMA_PROCESS_TYPE_DECODE,batch.get());
        if(status==1) throw std::length_error("Gemma 4 ran out of context space. Start a new chat.");
        if(status==-2) throw ResourcePause("Gemma 4 could not allocate memory. Close other apps and retry.");
        if(status) throw runtime_error("Gemma 4 could not process this message (code "+std::to_string(status)+").");
        held.insert(held.end(),tokens.begin()+pos,tokens.begin()+pos+n);
        pos+=n;
    }
    void decode(unsigned n,bool allLogits=false,const Visual *picture=nullptr){
        checkMemory(false);
        llama_batch_ext_clear(batch.get());
        const size_t width=picture?size_t(llama_model_n_embd_inp(model.get())):0;
        for(unsigned i=0;i<n;++i){
            llama_pos index=pos+i;
            const int added=picture?
                llama_batch_ext_add_embd(batch.get(),0,{picture->features.bytes?(const float *)picture->features.bytes+
                    (index-picture->start)*width:nullptr,1,width}):
                llama_batch_ext_add_token(batch.get(),0,tokens[index]);
            if(added!=int(i) || !llama_batch_ext_set_pos(batch.get(),i,&index) ||
               !llama_batch_ext_set_output_logits(batch.get(),i,allLogits || (!picture && i+1==n)))
                throw runtime_error("Cannot prepare the Gemma input batch.");
        }
        process(n);
    }
    void rewind(unsigned to){
        if(to>=pos) return;
        if(!llama_memory_seq_rm(llama_get_memory(ctx.get()),0,llama_pos(to),-1))
            throw runtime_error("Cannot roll back the Gemma context.");
        held.resize(to);
        pos=to;
    }
    // Keep the cache up to the first difference, such as the shared agent
    // instructions before a new screen. At least one token stays to decode.
    void reuse(){
        unsigned keep=0;
        const unsigned limit=std::min<size_t>(held.size(),tokens.size()-1);
        while(keep<limit && held[keep]==tokens[keep]) ++keep;
        auto compare=[&](const vector<Visual> &a,const vector<Visual> &b){
            for(const auto &v:a){
                if(v.start>=keep) continue;
                bool same=v.start+v.count()<=keep;
                if(same) same=std::any_of(b.begin(),b.end(),[&](const Visual &w){
                    return w.start==v.start && w.features==v.features;
                });
                if(!same) keep=v.start;
            }
        };
        compare(visuals,heldVisuals);
        compare(heldVisuals,visuals);
        if(keep<pos){
            auto memory=llama_get_memory(ctx.get());
            const auto oldest=llama_memory_seq_pos_min(memory,0);
            if(!keep || (oldest>0 && oldest+llama_model_n_swa(model.get())>int(keep))){
                llama_memory_clear(memory,true);
                held.clear();
                pos=0;
            }else rewind(keep);
        }
        reused=pos;
        heldVisuals=visuals;
    }
    struct Candidate {float score; int id;};
    template<int K> static int top(const float *v,Candidate (&best)[K]){
        auto lower=[](const Candidate &a,const Candidate &b){return a.score>b.score || (a.score==b.score && a.id<b.id);};
        int n=0;
        float floor=-std::numeric_limits<float>::infinity();
        for(int i=0;i<GemmaTokenizer::vocabSize;++i){
            if(!(v[i]>floor)) continue;
            if(n==K){std::pop_heap(best,best+n,lower); --n;}
            best[n++]={v[i],i};
            std::push_heap(best,best+n,lower);
            if(n==K) floor=best[0].score;
        }
        std::sort(best,best+n,lower);
        return n;
    }
    int sampleAt(int index,bool thinking,bool hasText){
        float *v=llama_get_logits_ith(ctx.get(),index);
        if(!v) throw runtime_error("Missing Gemma token probabilities.");
        const bool mayStop=thinking || hasText || !o.thinking;
        for(int id:gemma.controls)
            if(!(mayStop && (id==GemmaTokenizer::turnEnd || id==GemmaTokenizer::eos)) &&
               !(thinking && id==GemmaTokenizer::channelEnd)) v[id]=-std::numeric_limits<float>::infinity();
        if(o.greedy || o.temperature==0){
            float peak;
            vDSP_Length at;
            vDSP_maxvi(v,1,&peak,&at,GemmaTokenizer::vocabSize);
            if(!std::isfinite(peak)) throw runtime_error("Invalid Gemma token probabilities.");
            return int(at);
        }
        // Google's settings for Gemma 4: top-k 64, top-p 0.95, temperature 1.
        Candidate best[64];
        const int n=top(v,best);
        if(!n || !std::isfinite(best[0].score)) throw runtime_error("Invalid Gemma token probabilities.");
        const double heat=o.temperature>0?o.temperature:1,limit=o.topP>0 && o.topP<=1?o.topP:.95;
        double p[64],sum=0,seen=0;
        for(int i=0;i<n;++i) sum+=p[i]=exp(double(best[i].score-best[0].score));
        int k=0;
        do seen+=p[k++]; while(k<n && seen<limit*sum);
        if(heat!=1) for(int i=0;i<k;++i) p[i]=pow(p[i],1/heat);
        return best[std::discrete_distribution<int>(p,p+k)(rng)].id;
    }
    vector<int> lookupDraft(unsigned room) const {
        const int end=int(tokens.size());
        for(int k:{8,5}){
            for(int j=end-1;j>=k;--j){
                if(tokens[j-1]!=tokens.back() || memcmp(tokens.data()+j-k,tokens.data()+end-k,k*sizeof(int))) continue;
                vector<int> out;
                for(int i=j;i<end && out.size()<room && !gemma.control(tokens[i]);++i) out.push_back(tokens[i]);
                if(!out.empty()) return out;
                break;
            }
        }
        return {};
    }
    // Every step uses the position of the last accepted token, as the head was trained.
    vector<int> headDraft(unsigned room){
        vector<int> out;
        if(!draftCtx || state.empty()) return out;
        auto hidden=state;
        int id=tokens.back();
        const llama_pos at=pos;
        while(out.size()<room){
            llama_batch_ext_clear(draftBatch.get());
            if(llama_batch_ext_add_token(draftBatch.get(),0,id) || !llama_batch_ext_set_pos(draftBatch.get(),0,&at) ||
               !llama_batch_ext_set_embd_state(draftBatch.get(),0,{hidden.data(),1,hidden.size()}) ||
               !llama_batch_ext_set_output_logits(draftBatch.get(),0,true) ||
               llama_process(draftCtx.get(),LLAMA_PROCESS_TYPE_DECODE,draftBatch.get())) break;
            const float *v=llama_get_logits_ith(draftCtx.get(),0),*next=llama_get_embeddings_nextn_ith(draftCtx.get(),0);
            if(!v || !next) break;
            Candidate best[10];
            const int n=top(v,best);
            float sum=0;
            for(int i=0;i<n;++i) sum+=expf(best[i].score-best[0].score);
            if(!n || gemma.control(best[0].id) || 1/sum<mtpConfidence) break;
            out.push_back(id=best[0].id);
            memcpy(hidden.data(),next,hidden.size()*sizeof(float));
        }
        return out;
    }
    void remember(int index){
        if(!draftCtx) return;
        const float *h=llama_get_embeddings_nextn_ith(ctx.get(),index);
        if(h) state.assign(h,h+llama_model_n_embd_out(model.get()));
        else state.clear();
    }
    void turn(const string &user,const vector<int> &prefix={},const vector<Visual> &added={}) override {
        const auto before=tokens.size(),pictures=visuals.size();
        unsigned offset=0;
        auto input=gemma.turn(user,!before,o.thinking,prefix,&offset);
        const unsigned cap=ReplyBudget::capacity(o.ctx,before+input.size(),o.limit);
        if(o.thinking && cap<3) throw std::length_error("Think needs more room. Start a new chat.");
        try {
            tokens.insert(tokens.end(),input.begin(),input.end());
            for(auto v:added){v.start+=before+offset; visuals.push_back(v);}
            generate(cap,o.thinking?ReplyBudget::budget(cap,o.thinkBudget):0);
            if(config.streamed() && !o.keepWarm) releaseWeights();
        }catch(const Cancelled &){
            tokens.resize(before);
            visuals.resize(pictures);
            throw;
        }catch(...){
            tokens.resize(before);
            visuals.resize(pictures);
            releaseWeights();
            throw;
        }
    }
    void generate(unsigned cap,unsigned allowance){
        const unsigned prompt=unsigned(tokens.size());
        if(onBegin) onBegin(prompt,cap,allowance);
        resume();
        for(const auto &v:visuals)
            if(v.start+v.count()>=prompt ||
               v.features.length!=size_t(v.count())*llama_model_n_embd_inp(model.get())*sizeof(float))
                throw runtime_error("Invalid Gemma picture features.");
        reuse();
        const unsigned previous=pos;
        while(pos<prompt){
            if(cancelled()) throw Cancelled();
            unsigned n=std::min(promptBatch,prompt-pos);
            const Visual *picture=nullptr;
            for(const auto &v:visuals){
                if(pos>=v.start && pos<v.start+v.count()){picture=&v; n=std::min(n,v.start+v.count()-pos);}
                else if(v.start>pos) n=std::min(n,v.start-pos);
            }
            decode(n,false,picture);
            if(pos==prompt) remember(int(n)-1);
            else if(onPrefill) onPrefill(pos-previous,prompt-previous);
        }
        if(cancelled()) throw Cancelled();
        bool thinking=o.thinking,hasText=false;
        unsigned used=0;
        auto reason=ReplyBudget::Switch::Natural;
        drafted=accepted=0;
        auto halted=[&]{return cancelled() || stopNow();};
        auto next=[&](int index){
            if(thinking && (answerNow() || used>=allowance)) return int(GemmaTokenizer::channelEnd);
            return sampleAt(index,thinking,hasText);
        };
        auto write=[&](int id){
            auto piece=gemma.piece(id);
            if(thinking) ++used;
            else if(piece.find_first_not_of(" \t\r\n")!=string::npos) hasText=true;
            emit(id,piece);
        };
        const double begin=now();
        int id=next(-1);
        while(tokens.size()-prompt<cap){
            if(gemma.control(id)){
                if(!thinking) break;
                if(answerNow()) reason=ReplyBudget::Switch::Requested;
                else if(used>=allowance) reason=ReplyBudget::Switch::Limit;
                else if(id!=GemmaTokenizer::channelEnd) reason=ReplyBudget::Switch::EarlyStop;
                tokens.push_back(GemmaTokenizer::channelEnd);
                emit(GemmaTokenizer::channelEnd,{});
                thinking=false;
            }else{
                tokens.push_back(id);
                write(id);
            }
            const unsigned made=unsigned(tokens.size())-prompt;
            if(halted() || made>=cap) break;
            unsigned room=std::min(maxDraft,cap-made-1);
            if(thinking) room=std::min(room,allowance>used?allowance-used:0u);
            vector<int> draft;
            if(o.lookup && room){
                draft=lookupDraft(room);
                if(draft.empty()) draft=headDraft(std::min(room,mtpDraft));
            }
            const unsigned base=pos+1,k=unsigned(draft.size());
            tokens.insert(tokens.end(),draft.begin(),draft.end());
            decode(1+k,true);
            unsigned matched=0;
            bool stop=false;
            for(;;){
                id=next(int(matched));
                if(matched==k || id!=draft[matched]) break;
                ++matched;
                write(id);
                if((stop=halted())) break;
            }
            drafted+=k;
            accepted+=matched;
            tokens.resize(base+matched);
            remember(int(matched));
            rewind(base+matched);
            if(stop) break;
        }
        const size_t count=tokens.size()-prompt;
        const double elapsed=now()-begin;
        stats={count,tokens.size(),elapsed>0?count/elapsed:0,count==cap,cancelled(),used,reason};
    }
};
} // namespace q4
