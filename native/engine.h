#pragma once
#include "experts.h"

namespace q4 {
using Table=std::unordered_map<string,Buffer>;
struct Visual {
    unsigned start,cols,rows;
    NSData *features;
    unsigned count() const {return cols*rows;}
};
struct Engine {
    const ModelConfig config;
    Device gpu;
    vector<Visual> visuals;
    Buffer coordinates;
    void prepareVision(unsigned end){
        if(visuals.empty()) return;
        if(end>ctx) throw std::length_error("Visual context exceeds the engine capacity.");
        if(!coordinates.buf) coordinates=gpu.alloc(ctx*4);
        auto points=coordinates.data<unsigned>();
        unsigned cursor=0,rotary=0;
        auto put=[&](unsigned t,unsigned y,unsigned x){
            unsigned j=cursor++*4;
            points[j]=t; points[j+1]=y; points[j+2]=x; points[j+3]=0;
        };
        auto textUntil=[&](unsigned to){
            while(cursor<to){put(rotary,rotary,rotary);++rotary;}
        };
        for(const auto &v:visuals){
            if(!v.cols || !v.rows || v.cols>144 || v.rows>144 || v.count()>144 ||
               v.start<cursor || v.start>=end || v.count()>end-v.start ||
               v.features.length!=v.count()*2048*sizeof(float))
                throw runtime_error("Invalid visual context.");
            textUntil(v.start);
            for(unsigned i=0;i<v.count();++i) put(rotary,rotary+i/v.cols,rotary+i%v.cols);
            rotary+=std::max(v.cols,v.rows);
        }
        textUntil(ctx);
    }
    void embed(const int *ids,unsigned pos,unsigned n,Buffer dst){
        active->model.embed(ids,n,dst);
        for(const auto &v:visuals) {
            if(v.start>=pos+n) break;
            for(unsigned i=std::max(v.start,pos);i<std::min(pos+n,v.start+v.count());i++){
                if(ids[i-pos]!=248056) throw runtime_error("Misaligned visual input.");
                const auto *src=(const char *)v.features.bytes+(i-v.start)*2048*sizeof(float);
                for(unsigned h=0;h<4;h++) memcpy(dst.data()+(i-pos)*8192+h*2048,src,2048*sizeof(float));
            }
        }
    }
    std::unique_ptr<ActiveWeights> active;
    HotBudget hotBudget;
    bool adaptiveCache=false;
    bool parked=false;
    unsigned maxBoundMiB=0;
    // Only buffers overwritten before their next use can be lost safely.
    // Persistent state (KV, indexer keys, GDN state and convolution history,
    // pleHist) and any future buffers default to requiring a token replay.
    bool scratchOnly(id<MTLBuffer> b) const {
        if(!b) return false;
        for(const Buffer *s:{&input,&hidden,&x,&lo,&low,&gate,&mix,&y,&z,&ba,&attention,
                            &k,&v,&iq,&scores,&selected,&router,&experts,&coeff,&mid,&proj,
                            &pleKey,&pleVal,&pleGated,&logits,&paired,&emb,&draftHidden,
                            &draftOut,&shifted,&coordinates,&routeError})
            if(b==s->buf) return true;
        // forward flips bank before writing. Only a multi-row previous batch
        // can need its stored deltas to reconstruct the accepted prefix.
        for(const auto &c:cache)
            if(b==c.gdn[1-bank].buf || (prevN<=1 && b==c.gdn[bank].buf)) return true;
        return false;
    }
    bool restoreBuffers() {
        if(!parked) return false;
        bool lost=false;
        // Always restore every buffer, including scratch and those following
        // a lost state buffer. prepareVision regenerates coordinates below.
        for(id<MTLBuffer> b in gpu.buffers) {
            auto old=[b setPurgeableState:MTLPurgeableStateNonVolatile];
            if(old!=MTLPurgeableStateVolatile && old!=MTLPurgeableStateNonVolatile && !scratchOnly(b))
                lost=true;
        }
        parked=false;
        return lost;
    }
    static void checkPreload(ModelConfig config,bool draft){
        if(config.streamed()) return;
        if(!config.fits(NSProcessInfo.processInfo.physicalMemory,draft))
            throw ResourcePause("The model plus 4 GiB of working space exceeds this Mac’s memory. Select Hybrid.");
        HotBudget vm;
        vm.update(true,0);
        if(vm.level!=1 || vm.headroom<config.requiredAvailable(draft))
            throw ResourcePause("Too little memory available for preloading. Close other apps or select Hybrid.");
    }
    bool resume(unsigned end,const LoadProgress &onLoad={}) {
        if(active && !parked) return false;
        checkPressure();
        bool lost=restoreBuffers();
        if(!active){
            if(config.streamed()){
                const auto quota=hotBudget.update(true,std::max(end,allocated));
                active=std::make_unique<ActiveWeights>(gpu,withDraft,quota,config);
                hotBudget.slots=active->cache->quota;
            }else{
                checkPreload(config,withDraft);
                const size_t total=config.preloadBytes(withDraft);
                size_t done=0;
                auto step=[&](size_t count){
                    done+=count;
                    if(onLoad) onLoad(done);
                    checkPressure();
                    hotBudget.update(true,0);
                    if(hotBudget.level!=1 || hotBudget.headroom<ModelConfig::GiB)
                        throw ResourcePause("Memory pressure interrupted loading. Close other apps or select Hybrid.");
                };
                step(0);
                active=std::make_unique<ActiveWeights>(gpu,withDraft,0,config,step);
                if(done!=total) throw runtime_error("Incomplete model preload.");
            }
        }
        prepareVision(end);
        maxBoundMiB=0;
        return lost;
    }
    void rest(bool retain=false){
        adaptiveCache=false;
        if(!retain || config.streamed()) active.reset();
        if(parked) return;
        // Every command has finished. Permit the kernel to reclaim these
        // buffers at any time, even if this chat sits open in the background.
        for(id<MTLBuffer> b in gpu.buffers) [b setPurgeableState:MTLPurgeableStateVolatile];
        parked=true;
    }
    void trim(unsigned end){
        unsigned quota=hotBudget.update(false,std::max(end,allocated));
        auto &cache=active->cache;
        if(!cache){
            if(hotBudget.level!=1 || hotBudget.headroom<512*HotBudget::MiB)
                throw ResourcePause("Preloaded weights released under memory pressure. Try Hybrid.");
            return;
        }
        if(quota!=cache->quota){
            cache->resize(gpu,quota);
            hotBudget.slots=cache->quota;
        }
        if(adaptiveCache){
            // Either a draft or a target batch can be the first to grow KV.
            // Give up the corresponding spare capacity before growing it.
            size_t growth=0;
            if(end>allocated) {
                const size_t rows=kvSize(end)-allocated;
                growth=(withDraft?11u:10u)*sizeof(float)*
                    (rows*512+(ctx>2051 ? rows/4*64+(!allocated?(rawRows+MaxBatch-1)*128:0) : 0));
            }
            cache->rebalance(hotBudget,boundBytes()+growth);
        }
    }
    size_t boundBytes() const {
        size_t bytes=active->model.boundBytes;
        for(id<MTLBuffer> b in gpu.buffers) bytes+=b.length;
        if(!active->cache) return bytes;
        auto &c=*active->cache;
        bytes+=c.gates.length+c.ups.length+c.downs.length;
        bytes+=c.quota*c.slotBytes;
        return bytes;
    }
    void account(){
        const auto bytes=boundBytes();
        if(auto &cache=active->cache)
            cache->peakBudgetBytes=std::max(cache->peakBudgetBytes,bytes+cache->budget.slots*cache->slotBytes);
        maxBoundMiB=std::max(maxBoundMiB,unsigned((bytes+1048575)/1048576));
    }
    unsigned ctx;
    bool withDraft;
    unsigned prevPos=0,prevN=0,bank=0,replay=0;
    struct Cache { Buffer conv,state,k,v,raw,pool,gdn[2]; } cache[41];
    Buffer input, hidden, x, lo, low, gate, mix, y, z, ba, attention, k, v, iq, scores, selected,
           router, experts, coeff, mid, proj, pleKey, pleVal, pleGated, pleHist, logits,
           paired, emb, draftHidden, draftOut, shifted, routeError;
    Engine(unsigned capacity,bool draft,ModelConfig selection={}):config(selection),ctx(capacity),withDraft(draft) {
        config.requireLayout();
        hotBudget.quant=config.quant;
        checkPressure();
        if(ctx<16 || ctx>32768) throw runtime_error("Allowed context range is 16 to 32768");
        auto a=[&](unsigned n){return gpu.alloc(MaxBatch*n);};
        input=a(2048); hidden=a(8192); x=a(8192); lo=a(260); low=a(256);
        gate=a(8192); mix=a(2048); y=a(2048); z=a(12288); ba=a(64); attention=a(4096);
        k=a(512); v=a(512); iq=a(512); scores=a(8192); selected=a(2052);
        router=a(257); experts=a(8); coeff=a(9); mid=a(9*512); proj=a(9*2048);
        if(!config.streamed()) routeError=gpu.alloc(1);
        pleKey=a(8192); pleVal=a(2048); pleGated=a(8192); pleHist=gpu.alloc(32*8192);
        logits=a(Vocab);
        if(draft) {
            paired=a(16384); emb=a(8192); draftHidden=a(8192); draftOut=gpu.alloc(Vocab); shifted=a(8192);
        }
        for(int i=0;i<(draft?41:40);i++){
            Cache &c=cache[i];
            if(i%4!=3 && i!=40) {
                c.conv=gpu.alloc(16*8192);
                c.state=gpu.alloc(32*128*128);
                for(auto &b:c.gdn) b=a(8256);
            }
        }
    }

    // Grow one cache at a time so a 32K limit costs little for short turns.
    // Growth only happens between completed command buffers.
    static constexpr unsigned rawRows=32; // Also used by qsa_prepare_ring in qsa.metal
    static_assert(MaxBatch<=8 && rawRows==32);
    unsigned allocated=0;
    void clearKV(){
        for(auto &c:cache) for(Buffer *b:{&c.k,&c.v,&c.raw,&c.pool}) if(b->buf){
            [gpu.buffers removeObjectIdenticalTo:b->buf];
            *b={};
        }
        allocated=0;
    }
    unsigned kvSize(unsigned end) const {
        return std::min(ctx,end<=512?512u:((end+2047)/2048)*2048);
    }
    void reserve(unsigned end) {
        if(end<=allocated) return;
        if(end>ctx) throw runtime_error("KV cache limit exceeded");
        const unsigned size=kvSize(end);
        auto grow=[&](Buffer &b, unsigned length){
            Buffer next=gpu.alloc(length);
            if(b.buf){
                memcpy(next.data(),b.data(),b.buf.length);
                [gpu.buffers removeObjectIdenticalTo:b.buf];
            }
            b=next;
        };
        for(int i=0;i<(withDraft?41:40);i++) if(i==40 || i%4==3){
            auto &c=cache[i];
            grow(c.k,size*256); grow(c.v,size*256);
            if(ctx>2051){
                // Only the current four-token pool needs raw keys. The extra
                // rows keep a crossing projection contiguous for a full batch.
                if(!c.raw.buf) c.raw=gpu.alloc((rawRows+MaxBatch-1)*128);
                grow(c.pool,(size/4)*64);
            }
        }
        allocated=size;
    }
    void hc(const Table &w,const string &prefix,Buffer res,unsigned n,bool head=false){
        auto down=w.at(prefix+(head?"down.weight":"down_inject.weight"));
        gpu.run("group_norm",128,n,{res,w.at(prefix+"norm.weight"),x});
        gpu.mv(down,x,lo,n);
        gpu.run("hc_low",256,n,{lo,low},{down.rows,0});
        gpu.mv(w.at(prefix+"up.weight"),low,gate,n);
        gpu.run("hc_mix",128,16*n,{x,gate,mix});
    }

    void engram(unsigned n, unsigned pos){
        auto &w=active->model.params[1];
        gpu.mv(w.at("ple_key.weight"),input,pleKey,n);
        gpu.mv(w.at("ple_value.weight"),input,pleVal,n);
        gpu.run("ple_gate",128,n,{hidden,pleKey,pleVal,w.at("ple_norm_query.weight"),w.at("ple_norm_key.weight"),
                w.at("ple_norm_conv.weight"),pleGated,pleHist},{pos,n});
        gpu.run("ple_conv",128,64*n,{hidden,pleGated,pleHist,w.at("ple_conv1d.weight")},{pos,n});
    }

    void block(unsigned layer,Buffer res,unsigned pos,unsigned n,bool kvOnly=false) {
        auto &w=active->model.params[layer];
        Cache &c=cache[layer];
        Pair meta={pos,n};
        hc(w,"hc_attn_",res,n);
        if(layer<40 && layer%4!=3) {
            gpu.mv(w.at("attn_qkv_gate.weight"),mix,z,n);
            gpu.mv(w.at("ssm_beta_alpha.weight"),mix,ba,n);
            gpu.run("gdn_prep",32,64*n,{z,ba,w.at("ssm_conv1d.weight"),w.at("ssm_a"),
                        w.at("ssm_dt.bias"),c.conv,c.gdn[bank]},meta);
            gpu.run("gdn_step_single",128,1024,{c.gdn[bank],c.state,attention,c.gdn[1-bank]},{replay,n},1,1,true,3);
            gpu.run("gdn_gate",32,32*n,{attention,z,w.at("ssm_norm.weight")},meta);
            gpu.mv(w.at("ssm_out.weight"),attention,y,n);
        } else {
            if(ctx>2051) {
                gpu.mv(w.at("indexer.k_proj.weight"),mix,c.raw.add((pos%rawRows)*128*4),n);
                bool sparse=(pos+n>2051);
                if(sparse) gpu.mv(w.at("indexer.q_proj.weight"),mix,iq,n);
                if(!visuals.empty())
                    gpu.run("qsa_prepare_ring_vision",160,n,{c.raw,iq,w.at("indexer.k_norm.weight"),w.at("indexer.q_norm.weight"),c.pool,coordinates},meta,1,1,true,5);
                else gpu.run("qsa_prepare_ring",160,n,{c.raw,iq,w.at("indexer.k_norm.weight"),w.at("indexer.q_norm.weight"),c.pool},meta);
                if(sparse && !kvOnly){
                    gpu.run("qsa_score",256,(pos+n+31)/32,{c.pool,iq,scores},meta,n);
                    gpu.run("qsa_select",256,n,{scores,selected},meta);
                }
            }
            if(!kvOnly) gpu.mv(w.at("attn_q.weight"),mix,z,n);
            gpu.mv(w.at("attn_k.weight"),mix,k,n); gpu.mv(w.at("attn_v.weight"),mix,v,n);
            if(!visuals.empty())
                gpu.run("attn_prep_vision",32,(kvOnly?2:18)*n,{z,k,v,w.at("attn_q_norm.weight"),w.at("attn_k_norm.weight"),c.k,c.v,coordinates},meta,1,1,true,7);
            else gpu.run("attn_prep",32,(kvOnly?2:18)*n,{z,k,v,w.at("attn_q_norm.weight"),w.at("attn_k_norm.weight"),c.k,c.v},meta);
            if(kvOnly) return;
            gpu.run("attn_step",256,16*n,{z,c.k,c.v,attention,selected},meta);
            gpu.mv(w.at("attn_output.weight"),attention,y,n);
        }
        gpu.run("inject",128,64*n,{res,y,lo});
        hc(w,"hc_ffn_",res,n);
        gpu.run("moe_router",128,65,{mix,w.at("ffn_gate_inp.weight"),w.at("ffn_gate_inp_shexp.weight"),router},{},n);
        // Hybrid needs the CPU router IDs to stage weights. With the core
        // preloaded Metal can index all 256 experts without a round trip.
        if(active->cache){
            gpu.run("moe_top8",32,n,{router,experts,coeff});
            gpu.finish();
        }else gpu.run("moe_top8_direct",32,n,{router,experts,coeff,routeError});
        if(layer==40) {
            // Proposals have one input. Catch-up batches took the KV-only
            // exit above and never touch the prediction head's experts.
            if(n!=1) throw runtime_error("Invalid MTP proposal size");
            auto encode=[&](Buffer g,Buffer u){
                gpu.run("mtp_gate_up_cached",64,128,{mix,g,u,w.at("ffn_gate_shexp.weight"),
                            w.at("ffn_up_shexp.weight"),mid,experts},{},9,1,false);
            };
            Buffer down;
            if(active->cache) down=active->proposer->gather(gpu,*active->cache,experts,encode);
            else {
                encode(w.at("ffn_gate_exps.weight"),w.at("ffn_up_exps.weight"));
                down=w.at("ffn_down_exps.weight");
            }
            gpu.run("mtp_down_cached",64,256,{mid,down,w.at("ffn_down_shexp.weight"),proj,experts},{},9,1,false);
        } else if(!active->cache){
            const bool q4=config.quant==Quant::Q4,iq2=config.quant==Quant::IQ2;
            gpu.run(q4?"moe_gate_up_q4":iq2?"moe_gate_up_iq2":"moe_gate_up",64,128,
                    {mix,experts,w.at("ffn_gate_exps.weight"),w.at("ffn_up_exps.weight"),
                     w.at("ffn_gate_shexp.weight"),w.at("ffn_up_shexp.weight"),mid},{},9,n,false);
            gpu.run(q4?"moe_down_q4":iq2?"moe_down_iq2":"moe_down",64,256,
                    {mid,experts,w.at("ffn_down_exps.weight"),w.at("ffn_down_shexp.weight"),proj},{},9,n,false);
        } else {
            auto &cache=*active->cache;
            cache.gather(gpu,layer,experts,n,[&]{
                gpu.run(cache.gateKernel,64,128,{mix,experts,Buffer{cache.gates},
                            Buffer{cache.ups},w.at("ffn_gate_shexp.weight"),w.at("ffn_up_shexp.weight"),mid,
                            cache.retained(layer,0),cache.retained(layer,1),cache.retained(layer,2),
                            cache.retained(layer,3),cache.retained(layer,4)},{},9,n,false);
            });
            gpu.run(cache.downKernel,64,256,{mid,experts,Buffer{cache.downs},
                    w.at("ffn_down_shexp.weight"),proj,
                            cache.retained(layer,0),cache.retained(layer,1),cache.retained(layer,2),
                            cache.retained(layer,3),cache.retained(layer,4)},{},9,n,false);
        }
        gpu.run("moe_sum",128,4,{proj,coeff,y},{},n);
        gpu.run("inject",128,64*n,{res,y,lo});
    }

    void startBatch(){
        if(routeError.buf) *routeError.data<unsigned>()=0;
        gpu.start();
    }
    void finishBatch(){
        gpu.finish();
        if(routeError.buf && *routeError.data<unsigned>()) throw runtime_error("Invalid router result");
    }

    // Alternate two small delta buffers per GDN layer. Reconstruct the
    // accepted prefix from its first state and the previous batch's inputs.
    enum Output {None, Last, All};
    void forward(const vector<int> &tokens,unsigned pos,unsigned n,Output outputs) {
        if(n<1 || n>MaxBatch || pos+n>ctx || tokens.size()<pos+n) throw runtime_error("Invalid target batch");
        @autoreleasepool {
            if((!active || parked) && resume(pos+n) && pos) throw runtime_error("Conversation state must be replayed");
            trim(pos+n);
            checkPressure();
            reserve(pos+n);
            account();
            if(pos && (pos<=prevPos || pos>prevPos+prevN)) throw runtime_error("Invalid rollback");
            replay=pos==0 ? 0 : pos-prevPos+1;
            prevPos=pos; prevN=n; bank=1-bank;
            auto &model=active->model;
            embed(tokens.data()+pos,pos,n,hidden);
            active->ple.rows(tokens,pos,n,input.data());
            startBatch();
            for(unsigned i=0;i<40;i++){
                if(i==1) engram(n,pos);
                block(i,hidden,pos,n);
            }
            if(outputs!=None) {
                unsigned m=outputs==All?n:1;
                hc(model.output,"output_hc_",hidden.add((n-m)*8192*4),m,true);
                gpu.mv(model.output.at("output.weight"),mix,logits,m);
            }
            finishBatch();
        }
    }

    // Run the independent Q8 next-token head. Only its guesses may be shortlisted.
    // Earlier accepted target residuals refresh the proposer's KV cache, including
    // the first position after a correction. No draft logits are returned to users.
    int draft(const int *next,Buffer from,unsigned pos,unsigned n,unsigned shortlist,
              float minGap=0,bool *confident=nullptr) {
        if(n<1 || n>MaxBatch || !withDraft || pos+n>ctx) throw runtime_error("Invalid draft batch");
        @autoreleasepool {
            auto &model=active->model;
            auto &w=model.params[40];
            // A proposal can be first to cross a KV allocation boundary.
            if(pos+n>allocated){
                trim(pos+n);
                checkPressure();
                reserve(pos+n);
                account();
            }
            embed(next,pos,n,emb);
            startBatch();
            gpu.run("join_mtp",128,n,{from,emb,w.at("nextn.hnorm.weight"),w.at("nextn.enorm.weight"),paired});
            for(unsigned t=0;t<n;t+=2) {
                gpu.mv(w.at("nextn.eh_proj.weight"),paired.add(t*16384*4),
                       draftHidden.add(t*8192*4),4*std::min(2u,n-t));
            }
            block(40,draftHidden,pos,n,shortlist==0);
            if(shortlist){
                hc(w,"nextn.hc_head_",draftHidden.add((n-1)*8192*4),1,true);
                gpu.mv(model.output.at("output.weight"),mix,draftOut,1,shortlist);
            }
            finishBatch();
            if(!shortlist) return -1;
            float *d=draftOut.data();
            auto winner=std::max_element(d,d+shortlist);
            // A speculative row can cost hundreds of SSD reads. If another
            // draft logit is close, leave this step to the target alone.
            if(minGap>0) {
                const float threshold=*winner-minGap;
                bool strong=true;
                for(auto p=d;p<d+shortlist;++p) if(p!=winner){
                    if(*p>threshold) return -1;
                    if(confident && *p>*winner-5.f) strong=false;
                }
                if(confident) *confident=strong;
            }
            return int(winner-d);
        }
    }
};
}
