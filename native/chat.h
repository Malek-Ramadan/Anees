#pragma once
#include "eval.h"
#include "reply.h"
#include <random>
#include <functional>
namespace q4 {
struct Options {
    unsigned ctx=32768, limit=0, thinkBudget=ReplyBudget::defaultReasoning, draft=2, batch=8, seed=1, shortlist=65536;
    bool thinking=false, forbidThinking=false, keepWarm=false, greedy=false, lookup=true, timings=true, spare=true, adaptive=true;
    float temperature=-1.f, topP=-1.f, presencePenalty=-1.f;
};

// Extra proposals cost an expert lookup and a verification row. Stop making
// second guesses for a while if too few actually reach the output.
struct DraftWindow {
    unsigned trials=0,hits=0,pause=0;
    bool allow(){
        if(!pause) return true;
        --pause;
        return false;
    }
    void record(bool accepted){
        hits+=accepted;
        if(++trials==12){
            if(hits<8) pause=32;
            hits=trials=0;
        }
    }
};

// Always draw answer text from the target. When its sample differs from
// a proposal, discard that proposal and its entire suffix, and emit the sample.
// Only target draws advance the RNG, even in stochastic mode.
struct Sampler {
    Options options;
    std::mt19937 rng;
    Sampler(const Options &o):options(o),rng(o.seed){}
    int sample(float *v, const vector<int> &history, unsigned end) {
        if(options.greedy || options.temperature==0.f) return best(v);
        const float penalty=options.presencePenalty>=0.f ? options.presencePenalty : (options.thinking ? 0.f : 1.5f);
        if(penalty>0.f) {
            int previous[64],n=0;
            for(unsigned i=end>64?end-64:0;i<end;i++) {
                int t=history[i];
                if(std::find(previous,previous+n,t)==previous+n) {
                    previous[n++]=t;
                    v[t]-=penalty;
                }
            }
        }
        // Same top-k, top-p, temperature order as the local chat settings.
        constexpr int K=20;
        int ids[K];
        for(int j=0;j<K;j++) ids[j]=j;
        auto better=[&](int a,int b){return v[a]>v[b] || (v[a]==v[b] && a<b);};
        std::sort(ids,ids+K,better);
        for(int j=K;j<int(Vocab);j++) if(v[j]>v[ids[K-1]]) {
            int k=K-1;
            while(k && better(j,ids[k-1])) {ids[k]=ids[k-1]; k--;}
            ids[k]=j;
        }
        double p[K],sum=0;
        for(int j=0;j<K;j++) sum+=p[j]=exp(double(v[ids[j]]-v[ids[0]]));
        const double topP=(options.topP>0.f && options.topP<=1.f) ? double(options.topP) : (options.thinking?.95:.8);
        double cdf=0;
        int k=0;
        do { cdf+=p[k++]; } while(k<K && cdf<topP*sum);
        const double temp=options.temperature>0.f ? double(options.temperature) : (options.thinking?1.0:.7);
        if(temp!=1.0) for(int j=0;j<k;j++) p[j]=pow(p[j],1.0/temp);
        return ids[std::discrete_distribution<int>(p,p+k)(rng)];
    }
};

struct Cancelled {};
// One set of callbacks, accepted IDs and statistics for both Mac chat engines.
struct ChatSession {
    std::function<void(int,const string&)> emit=[](int,const string &s){std::cout<<s<<std::flush;};
    std::function<bool()> cancelled=[] { return false; };
    std::function<bool()> stopNow=[] { return false; };
    std::function<bool()> answerNow=[] {return false;};
    std::function<void(unsigned prompt,unsigned capacity,unsigned reasoning)> onBegin;
    std::function<void(unsigned done,unsigned total)> onPrefill;
    std::function<void(size_t done,size_t total)> onLoad;
    struct Stats {
        size_t count=0,context=0;
        double rate=0;
        bool truncated=false,stopped=false;
        unsigned reasoningTokens=0;
        ReplyBudget::Switch transition=ReplyBudget::Switch::Natural;
        size_t peakBudgetBytes=0,spareHits=0;
    } stats;
    Tokenizer &tok;
    Options o;
    vector<int> tokens;
    unsigned pos=0;
    ChatSession(Tokenizer &tokenizer,Options options):tok(tokenizer),o(options){tokens.reserve(o.ctx);}
    virtual ~ChatSession()=default;
    virtual void turn(const string &user,const vector<int> &prefix={},const vector<Visual> &added={})=0;
    virtual bool loaded() const=0;
    virtual void releaseWeights()=0;
    virtual bool endsReasoning(int token) const=0;
};
struct Session : ChatSession {
    struct PrefixSnapshot {
        unsigned ctx=0, pos=0, prevPos=0, prevN=0, bank=0;
        bool withDraft=false;
        vector<int> tokens;
        std::array<float,8192> last{};
        vector<uint8_t> pleHist;
        struct GdnLayer { vector<uint8_t> conv, state; };
        struct AttnLayer { unsigned layer=0; vector<uint8_t> k, v, raw, pool; };
        vector<GdnLayer> gdn;
        vector<AttnLayer> attn;
        bool valid() const { return pos>0 && pos==tokens.size() && prevN==1 && prevPos+1==pos; }
        void clear() { *this=PrefixSnapshot{}; }
    };
    Engine &e;
    Sampler sampler;
    std::array<float,8192> last{};
    vector<float> pendingMtpHidden;
    unsigned pendingMtpPos=0, pendingMtpCount=0;
    Session(Engine &engine,Tokenizer &tokenizer,Options options):
        ChatSession(tokenizer,options),e(engine),sampler(options){}
    bool loaded() const override {return e.active!=nullptr;}
    void releaseWeights() override {e.rest();}
    bool endsReasoning(int token) const override {return Tokenizer::endsThinking(token);}
    void clear() {e.clearKV(); e.visuals.clear(); pos=0; tokens.clear(); last.fill(0); pendingMtpCount=0; sampler.rng.seed(o.seed);}
    void resetSequenceKeepKV() {e.visuals.clear(); pos=0; tokens.clear(); last.fill(0); pendingMtpCount=0; sampler.rng.seed(o.seed);}

    // Prefill a static text-only prefix once and snapshot every persistent
    // Engine/Session buffer so stateless agent turns skip re-prefilling it.
    bool buildPrefixSnapshot(const vector<int> &prefixTokens, PrefixSnapshot &snap) {
        snap.clear();
        if(prefixTokens.empty() || prefixTokens.size()>=o.ctx) return false;
        const unsigned P=unsigned(prefixTokens.size());
        resetSequenceKeepKV();
        e.hotBudget.adaptive=o.spare;
        e.resume(P,[&](size_t done){
            if(cancelled()) throw Cancelled();
            if(onLoad) onLoad(done,e.config.preloadBytes(e.withDraft));
        });
        e.reserve(P);
        tokens=prefixTokens;
        // Prefill the static prefix in one layer-by-layer chunk when possible;
        // prefill() leaves GDN state at prevN=1 after token P-1 automatically.
        if(o.batch==MaxBatch && P>MaxBatch){
            while(pos<P){
                if(cancelled()) throw Cancelled();
                unsigned chunkCap=e.hotBudget.level>=3 ? 128u :
                    (e.hotBudget.level==2 || e.hotBudget.headroom<3072*HotBudget::MiB) ? 512u :
                    (e.hotBudget.headroom<4608*HotBudget::MiB) ? 1024u : Engine::PrefillMax;
                unsigned n=std::min(chunkCap,P-pos);
                if(n>MaxBatch){
                    if(!e.prefill(tokens,pos,n,Engine::None,last.data(),cancelled))
                        throw Cancelled();
                    pos+=n;
                } else {
                    while(pos+1<P){
                        if(cancelled()) throw Cancelled();
                        unsigned b=std::min(o.batch,P-1-pos);
                        e.forward(tokens,pos,b,Engine::None);
                        commit(b,false);
                    }
                    if(pos<P){
                        if(cancelled()) throw Cancelled();
                        e.forward(tokens,P-1,1,Engine::None);
                        commit(1,false);
                    }
                }
            }
        } else {
            // Run all tokens before the last in full batches, then finish with a single-token
            // batch (prevN=1) so GDN state already holds the exact state after token P-1.
            while(pos+1<P) {
                if(cancelled()) throw Cancelled();
                unsigned n=std::min(o.batch,P-1-pos);
                e.forward(tokens,pos,n,Engine::None);
                commit(n,false);
            }
            if(cancelled()) throw Cancelled();
            e.forward(tokens,P-1,1,Engine::None);
            commit(1,false);
        }
        flushMtp();
        if(cancelled()) throw Cancelled();

        snap.ctx=e.ctx;
        snap.pos=pos;
        snap.prevPos=e.prevPos;
        snap.prevN=e.prevN;
        snap.bank=e.bank;
        snap.withDraft=e.withDraft;
        snap.tokens=tokens;
        snap.last=last;
        auto copyBuf=[](const Buffer &b, size_t bytes){
            vector<uint8_t> out(bytes);
            if(bytes) memcpy(out.data(),b.data(),bytes);
            return out;
        };
        snap.pleHist=copyBuf(e.pleHist,32*8192*sizeof(float));
        const unsigned layers=e.withDraft?41u:40u;
        for(unsigned i=0;i<layers;++i){
            auto &c=e.cache[i];
            if(i<40 && i%4!=3){
                snap.gdn.push_back({copyBuf(c.conv,16*8192*sizeof(float)),
                                    copyBuf(c.state,32*128*128*sizeof(float))});
            }else{
                PrefixSnapshot::AttnLayer al;
                al.layer=i;
                al.k=copyBuf(c.k,size_t(P)*256*sizeof(float));
                al.v=copyBuf(c.v,size_t(P)*256*sizeof(float));
                if(e.ctx>2051){
                    al.raw=copyBuf(c.raw,size_t(Engine::rawRows+MaxBatch-1)*128*sizeof(float));
                    al.pool=copyBuf(c.pool,size_t(P/4)*64*sizeof(float));
                }
                snap.attn.push_back(std::move(al));
            }
        }
        return snap.valid();
    }

    bool restorePrefixSnapshot(const PrefixSnapshot &snap) {
        if(!snap.valid() || snap.ctx!=e.ctx || snap.withDraft!=e.withDraft || snap.pos>=o.ctx) return false;
        e.hotBudget.adaptive=o.spare;
        e.resume(snap.pos,[&](size_t done){
            if(cancelled()) throw Cancelled();
            if(onLoad) onLoad(done,e.config.preloadBytes(e.withDraft));
        });
        e.reserve(snap.pos);
        tokens=snap.tokens;
        pos=snap.pos;
        e.prevPos=snap.prevPos;
        e.prevN=snap.prevN;
        e.bank=snap.bank;
        e.replay=0;
        e.visuals.clear();
        last=snap.last;
        pendingMtpCount=0;
        sampler.rng.seed(o.seed);
        memcpy(e.pleHist.data(),snap.pleHist.data(),snap.pleHist.size());
        size_t gi=0;
        for(unsigned i=0;i<40;++i){
            if(i%4!=3){
                auto &c=e.cache[i];
                const auto &g=snap.gdn[gi++];
                memcpy(c.conv.data(),g.conv.data(),g.conv.size());
                memcpy(c.state.data(),g.state.data(),g.state.size());
            }
        }
        for(const auto &al:snap.attn){
            auto &c=e.cache[al.layer];
            if(!al.k.empty()) memcpy(c.k.data(),al.k.data(),al.k.size());
            if(!al.v.empty()) memcpy(c.v.data(),al.v.data(),al.v.size());
            if(e.ctx>2051){
                if(!al.raw.empty()) memcpy(c.raw.data(),al.raw.data(),al.raw.size());
                if(!al.pool.empty()) memcpy(c.pool.data(),al.pool.data(),al.pool.size());
            }
        }
        return true;
    }

    // Run a single stateless turn while reusing (or populating) a static
    // system-prompt PrefixSnapshot so only the dynamic screen/user suffix is prefilled.
    bool turnWithPrefixCache(const string &user, const vector<int> &prefix,
                             const vector<Visual> &added, PrefixSnapshot &snap,
                             unsigned *prefilledCount=nullptr) {
        unsigned offset=0;
        auto t=tok.turn(user,true,o.thinking,prefix,&offset);
        auto sysPrefix=tok.turnSystemPrefix(o.thinking);
        const bool canCache=!sysPrefix.empty() && t.size()>sysPrefix.size() &&
            memcmp(t.data(),sysPrefix.data(),sysPrefix.size()*sizeof(int))==0;
        if(!canCache){
            resetSequenceKeepKV();
            if(prefilledCount) *prefilledCount=unsigned(t.size());
            turn(user,prefix,added);
            return false;
        }
        const unsigned P=unsigned(sysPrefix.size());
        const unsigned cap=ReplyBudget::capacity(o.ctx,t.size(),o.limit);
        const auto randomState=sampler.rng;
        auto rollback=[&]{
            e.clearKV();
            e.visuals.clear();
            pos=0;
            tokens.clear();
            last.fill(0);
            pendingMtpCount=0;
            sampler.rng=randomState;
        };
        try {
            const bool hit=snap.valid() && snap.tokens==sysPrefix && restorePrefixSnapshot(snap);
            if(!hit){
                if(!buildPrefixSnapshot(sysPrefix,snap)){
                    resetSequenceKeepKV();
                    if(prefilledCount) *prefilledCount=unsigned(t.size());
                    turn(user,prefix,added);
                    return false;
                }
            }
            for(auto image:added){
                image.start+=offset;
                e.visuals.push_back(image);
            }
            vector<int> delta(t.begin()+P,t.end());
            if(prefilledCount) *prefilledCount=hit ? unsigned(delta.size()) : unsigned(t.size());
            generate(delta,cap);
            return hit;
        } catch(...) {
            rollback();
            throw;
        }
    }

    void flushMtp() {
        if(!pendingMtpCount) return;
        const unsigned count=pendingMtpCount, startPos=pendingMtpPos;
        pendingMtpCount=0;
        memcpy(e.shifted.data(),pendingMtpHidden.data(),size_t(count)*8192*4);
        e.draft(tokens.data()+startPos,e.shifted,startPos,count,0);
    }

    void commit(unsigned n, bool firstDraftCached, bool defer=false) {
        if(e.withDraft) {
            // Align the MTP inputs with (token[t], target_hidden[t-1]).
            const unsigned start=firstDraftCached?1:0;
            if(n>start) {
                const unsigned count=n-start;
                if(defer && count<MaxBatch && !pendingMtpCount){
                    pendingMtpHidden.resize(size_t(count)*8192);
                    if(!start){
                        memcpy(pendingMtpHidden.data(),last.data(),8192*4);
                        if(count>1) memcpy(pendingMtpHidden.data()+8192,e.hidden.data(),size_t(count-1)*8192*4);
                    } else {
                        memcpy(pendingMtpHidden.data(),e.hidden.data(),size_t(count)*8192*4);
                    }
                    pendingMtpPos=pos+start;
                    pendingMtpCount=count;
                } else {
                    if(!cancelled()) flushMtp();
                    if(!start) memcpy(e.shifted.data(),last.data(),8192*4);
                    if(n>1) memcpy(e.shifted.data()+8192,e.hidden.data(),(n-1)*8192*4);
                    e.draft(tokens.data()+pos+start,e.shifted.add(start*8192*4),pos+start,count,0);
                }
            }
            memcpy(last.data(),e.hidden.data()+(n-1)*8192,8192*4);
        }
        pos+=n;
    }

    unsigned lookup(unsigned maxCount) {
        if(!o.lookup || !maxCount || tokens.size()<5) return 0;
        const unsigned end=tokens.size();
        const bool inRam=!e.config.streamed();
        // Try exact 8-token match first; in RAM mode also fall back to 6- and
        // 4-token suffixes where extra verification rows are cheap.
        auto matchLen=[&](unsigned k,unsigned cap)->unsigned {
            if(end<=k) return 0;
            for(int j=int(end)-1;j>=int(k);--j) {
                if(tokens[j-1]!=tokens.back() || memcmp(tokens.data()+j-k,tokens.data()+end-k,k*4)) continue;
                unsigned n=std::min(cap,end-unsigned(j));
                for(unsigned i=0;i<n;i++) {
                    // Repeated answers often match right up to an earlier turn's
                    // delimiter. Stop before it, even if the target agrees.
                    if(tok.stop(tokens[j+i]) || (tokens[j+i]>=248053 && tokens[j+i]<=248057)) return i;
                    tokens.push_back(tokens[j+i]);
                }
                return n;
            }
            return 0;
        };
        if(unsigned n=matchLen(8,maxCount)) return n;
        const bool warmCache=!inRam && e.active && e.active->cache && e.active->cache->quota>=32;
        if(inRam || warmCache){
            if(unsigned n=matchLen(6,maxCount)) return n;
            if(inRam) if(unsigned n=matchLen(4,std::min(maxCount,4u))) return n;
        }
        return 0;
    }

    void turn(const string &user,const vector<int> &prefix={},const vector<Visual> &added={}) override {
        const auto before=tokens.size();
        const auto previousImages=e.visuals.size();
        unsigned offset=0;
        auto t=tok.turn(user,tokens.empty(),o.thinking,prefix,&offset);
        const unsigned cap=ReplyBudget::capacity(o.ctx,before+t.size(),o.limit);
        const auto randomState=sampler.rng;
        // A discarded prefill or partial batch must be replayed next turn.
        // Return its KV allocation now, including any partially grown buffers.
        auto rollback=[&]{
            tokens.resize(before);
            e.visuals.resize(previousImages);
            e.clearKV();
            pos=0;
            last.fill(0);
            pendingMtpCount=0;
            sampler.rng=randomState;
        };
        try {
            for(auto image:added){
                image.start+=before+offset;
                e.visuals.push_back(image);
            }
            generate(t,cap);
        } catch(...) {
            rollback();
            throw;
        }
    }

    // Run a pre-tokenized prompt (e.g. from the local OpenAI server). When the
    // new prompt extends the exact accepted prefix in KV/GDN state, only the
    // appended suffix is prefilled; otherwise state resets cleanly.
    unsigned completeTokens(const vector<int> &promptTokens,const Options &requestOptions) {
        if(promptTokens.empty()) throw runtime_error("Prompt is empty.");
        const bool reuse=pos>0 && pos==tokens.size() && e.visuals.empty() &&
                         promptTokens.size()>pos &&
                         memcmp(promptTokens.data(),tokens.data(),pos*sizeof(int))==0;
        if(!reuse) clear();
        const unsigned cached=reuse ? pos : 0;
        const auto before=tokens.size();
        const unsigned cap=ReplyBudget::capacity(o.ctx,promptTokens.size(),requestOptions.limit);
        const Options savedOptions=o;
        o.limit=requestOptions.limit;
        o.thinking=requestOptions.thinking;
        o.forbidThinking=requestOptions.forbidThinking;
        o.thinkBudget=requestOptions.thinkBudget;
        o.greedy=requestOptions.greedy;
        o.seed=requestOptions.seed;
        o.temperature=requestOptions.temperature;
        o.topP=requestOptions.topP;
        o.presencePenalty=requestOptions.presencePenalty;
        sampler.options=o;
        sampler.rng.seed(o.seed);
        vector<int> delta(promptTokens.begin()+before,promptTokens.end());
        auto rollback=[&]{
            tokens.resize(before);
            e.clearKV();
            pos=0;
            last.fill(0);
            pendingMtpCount=0;
            o=savedOptions;
            sampler.options=o;
        };
        try {
            generate(delta,cap);
            o=savedOptions;
            sampler.options=o;
            return cached;
        } catch(...) {
            rollback();
            throw;
        }
    }

    void generate(const vector<int> &t,unsigned cap) {
        const unsigned prompt=unsigned(tokens.size()+t.size());
        ReplyBudget budget(o.thinking,cap,o.thinkBudget);
        if(onBegin) onBegin(prompt,cap,budget.allowance);
        struct Release {
            Engine &e;
            bool retain=false;
            bool keepStreamed=false;
            ~Release(){ e.rest(retain,keepStreamed); }
        } release{e,false,o.keepWarm};
        e.hotBudget.adaptive=o.spare;
        if(e.resume(prompt,[&](size_t done){
            if(cancelled()) throw Cancelled();
            if(onLoad) onLoad(done,e.config.preloadBytes(e.withDraft));
        })) {
            pos=0; last.fill(0); pendingMtpCount=0;
        }
        tokens.insert(tokens.end(),t.begin(),t.end());
        const unsigned newPrompt=prompt-pos;
        const unsigned prefillStart=pos;
        double start=now();
        while(pos<prompt) {
            if(cancelled()) throw Cancelled();
            const unsigned remaining=prompt-pos;
            if(o.batch==MaxBatch && remaining>MaxBatch){
                if(pendingMtpCount) flushMtp();
                const unsigned chunkCap=e.hotBudget.level>=3 ? 128u :
                    (e.hotBudget.level==2 || e.hotBudget.headroom<3072*HotBudget::MiB) ? 512u :
                    (e.hotBudget.headroom<4608*HotBudget::MiB) ? 1024u : Engine::PrefillMax;
                const unsigned n=std::min(chunkCap,remaining);
                const unsigned baseDone=pos-prefillStart;
                auto layerProgress=[&](unsigned layerDone,unsigned layerTotal){
                    if(onPrefill && newPrompt>64){
                        unsigned approx=baseDone+unsigned((uint64_t(n)*layerDone)/layerTotal);
                        if(approx<newPrompt) onPrefill(approx,newPrompt);
                    }
                };
                if(!e.prefill(tokens,pos,n,pos+n==prompt?Engine::Last:Engine::None,
                              e.withDraft?last.data():nullptr,cancelled,layerProgress))
                    throw Cancelled();
                pos+=n;
                if(onPrefill && newPrompt>64 && pos<prompt) onPrefill(pos-prefillStart,newPrompt);
            } else {
                unsigned n=std::min(o.batch,remaining);
                e.forward(tokens,pos,n,pos+n==prompt?Engine::Last:Engine::None);
                commit(n,false);
                if(onPrefill && newPrompt>64 && pos<prompt) onPrefill(pos-prefillStart,newPrompt);
            }
        }
        if(cancelled()) throw Cancelled();
        auto choose=[&](float *v,unsigned end){
            if(o.forbidThinking && !o.thinking) Tokenizer::maskAnswerControls(v,false);
            return budget.choose(v,budget.reasoning && answerNow(),[&]{return sampler.sample(v,tokens,end);});
        };
        auto publish=[&](int id){
            auto piece=tok.piece(id);
            budget.accept(id,piece);
            emit(id,piece);
        };
        int next=choose(e.logits.data(),pos);
        double begin=now();
        if(e.active->cache) e.active->cache->misses=0;
        // Enable only after the dense weights and prompt have been used.
        e.adaptiveCache=o.spare && e.config.streamed() && e.config.quant==Quant::Q4;
        unsigned drafted=0,accepted=0,matched=0,passes=0,extended=0,extraHits=0;
        unsigned attempted=0,hits=0,cooldown=0;
        DraftWindow second;
        while(!tok.stop(next)) {
            publish(next);
            tokens.push_back(next);
            if(tokens.size()-prompt>=cap || cancelled() || stopNow()) break;
            if(o.spare && e.active->cache && e.config.quant!=Quant::Q4) e.active->cache->rebalance(passes==0);
            unsigned room=std::min(MaxBatch-1,prompt+cap-unsigned(tokens.size())-1);
            // Never evaluate a draft suffix past a scheduled phase change.
            if(budget.reasoning) room=std::min(room,budget.allowance-budget.used);
            unsigned guesses=lookup(room);
            bool mtp=false;
            if(guesses) {
                matched+=guesses;
                if(!cancelled()) flushMtp();
            } else if(cooldown) {
                --cooldown;
                if(!cancelled()) flushMtp();
            } else if(e.withDraft && o.draft && room) {
                const bool inRam=!e.config.streamed();
                const unsigned cachedSlots=(!inRam && e.active && e.active->cache) ? e.active->cache->quota : 0u;
                const unsigned maxDepth=!o.adaptive ? o.draft :
                    (inRam ? 4u : (cachedSlots>=48 ? std::max(o.draft,4u) :
                                   cachedSlots>=32 ? std::max(o.draft,3u) : o.draft));
                const unsigned depth=std::min(room,maxDepth);
                Buffer prevDraftHidden=e.draftHidden;
                for(unsigned i=0;i<depth;i++){
                    if(i && cancelled()) break;
                    // Never cross a reasoning boundary or extend an uncertain
                    // proposal. The target still samples every output token.
                    const bool wantExtend=o.adaptive && i+1<depth && (!i ? second.allow() : true);
                    bool confident=false;
                    const float minGap=!o.adaptive ? 0.f :
                        (inRam ? (i==0 ? 0.f : (i==1 ? 1.5f : (i==2 ? 2.5f : 3.5f)))
                               : (cachedSlots>=48
                                   ? (i==0 ? 0.5f : (i==1 ? 2.0f : (i==2 ? 3.0f : 4.0f)))
                                   : (cachedSlots>=32
                                       ? (i==0 ? 0.75f : (i==1 ? 2.5f : 3.5f))
                                       : (i ? 3.f : 1.f))));
                    const float strongGap=inRam
                        ? (i==0 ? 1.5f : (i==1 ? 2.5f : 3.5f))
                        : (cachedSlots>=48
                            ? (i==0 ? 2.5f : (i==1 ? 3.5f : 4.5f))
                            : (cachedSlots>=32 ? (i==0 ? 3.5f : 4.5f) : 5.f));
                    int proposal=-1;
                    if(!i && pendingMtpCount && pendingMtpCount+1<=MaxBatch){
                        // Fuse deferred MTP KV catch-up with the next proposal in one pass.
                        const unsigned cnt=pendingMtpCount, startPos=pendingMtpPos;
                        pendingMtpCount=0;
                        memcpy(e.shifted.data(),pendingMtpHidden.data(),size_t(cnt)*8192*4);
                        memcpy(e.shifted.data()+size_t(cnt)*8192,last.data(),8192*4);
                        proposal=e.draft(tokens.data()+startPos,e.shifted,startPos,cnt+1,o.shortlist,
                                         minGap,wantExtend?&confident:nullptr,strongGap);
                        prevDraftHidden=e.draftHidden.add(size_t(cnt)*8192*4);
                    } else {
                        if(!i) { flushMtp(); memcpy(e.shifted.data(),last.data(),8192*4); }
                        proposal=e.draft(&tokens.back(),i?prevDraftHidden:e.shifted,pos+i,1,o.shortlist,
                                         minGap,wantExtend?&confident:nullptr,strongGap);
                        prevDraftHidden=e.draftHidden;
                    }
                    mtp=true; // even a declined first guess has populated KV
                    if(proposal<0 || tok.stop(proposal)) break;
                    if(o.forbidThinking && !o.thinking &&
                       (Tokenizer::startsThinking(proposal) || Tokenizer::endsThinking(proposal))) break;
                    tokens.push_back(proposal);
                    ++guesses;
                    if(o.adaptive && (!confident || Tokenizer::endsThinking(proposal))) break;
                }
            } else {
                if(!cancelled()) flushMtp();
            }
            drafted+=guesses;
            e.forward(tokens,pos,1+guesses,Engine::All);
            ++passes;
            unsigned j=0;
            for(;j<=guesses;j++) {
                if(cancelled() || stopNow()) break;
                next=choose(e.logits.data()+j*Vocab,pos+j+1);
                if(tok.stop(next) || j==guesses || tokens[pos+j+1]!=next) break;
                ++accepted;
                publish(next);
                if(stopNow()) { ++j; break; }
            }
            // Back off on low acceptance and probe again after 32 passes.
            if(mtp && guesses) {
                if(o.adaptive && guesses>1){
                    ++extended;
                    extraHits+=j>=2;
                    second.record(j>=2);
                }
                attempted+=guesses;
                hits+=j;
                if(attempted>=24) {
                    if(hits*4<attempted) cooldown=32;
                    attempted=hits=0;
                }
            }
            tokens.resize(pos+1+j);
            const bool moreTokens=!tok.stop(next) && (tokens.size()-prompt+1<cap) && !cancelled() && !stopNow();
            commit(1+j,mtp,moreTokens);
            if(cancelled() || stopNow()) break;
        }
        if(!cancelled()) flushMtp();
        double elapsed=now()-begin;
        auto count=tokens.size()-prompt;
        stats={count,tokens.size(),count>1?(count-1)/elapsed:0,count==cap,cancelled(),budget.used,budget.reason};
        release.retain=!stats.stopped;
        if(e.active->cache){
            stats.peakBudgetBytes=e.active->cache->peakBudgetBytes;
            stats.spareHits=e.active->cache->spareHits;
        }
        if(o.timings) {
            std::cout<<"\n"<<std::flush;
            std::cerr<<"input "<<newPrompt<<" in "<<begin-start<<" s, generated "<<count
                 <<" in "<<elapsed<<" s, "<<(count>1?(count-1)/elapsed:0)
                 <<" t/s, "<<passes<<" target passes, accepted "<<accepted<<"/"<<drafted
                 <<" ("<<matched<<" proposed by lookup), context "<<tokens.size()<<"/"<<o.ctx;
            std::cerr<<", reply capacity "<<cap;
            if(count==cap) std::cerr<<(tokens.size()==o.ctx?" [context full]":" [limit]");
            if(o.thinking){
                std::cerr<<", reasoning "<<budget.used<<"/"<<budget.allowance;
                if(budget.reason!=ReplyBudget::Switch::Natural) std::cerr<<" [inserted end-of-thinking token]";
            }
            if(!e.active->cache){
                std::cerr<<", preloaded "<<e.config.preloadBytes(e.withDraft)/double(ModelConfig::GiB)<<" GiB\n";
                return;
            }
            const auto &cache=*e.active->cache;
            const auto &head=e.active->proposer;
            std::cerr<<", peak model buffers "<<e.maxBoundMiB<<" MiB"
                     <<", final retained slots/layer "<<cache.quota
                     <<", reclaimable cache budget "<<cache.peakSpareMiB<<" MiB"
                     <<", generation loads "<<cache.misses<<" target experts and "
                     <<(head?head->misses:0)<<" draft experts"
                     <<", reused "<<(head?head->proposals*DraftExperts::count-head->misses:0)<<" draft experts"
                     <<", accepted second guesses "<<extraHits<<"/"<<extended
                     <<", retained "<<cache.carried<<" experts across "<<cache.resizes<<" resizes";
            if(e.config.quant==Quant::Q4){
                std::cerr<<", peak combined budget "<<stats.peakBudgetBytes/1e9<<" GB"
                         <<", reclaimable hits "<<stats.spareHits
                         <<", cache growth/shrink "<<cache.expansions<<"/"<<cache.contractions
                         <<", purged banks "<<cache.discarded;
                std::cerr<<(cache.packed.file>=0?", packed Q4_K":", original Q4_K shards");
            }
            std::cerr<<"\n";
        }
    }
};
}
