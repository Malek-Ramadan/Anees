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
        if(active && !parked){ prepareVision(end); return false; }
        checkPressure();
        bool lost=restoreBuffers();
        if(!active){
            if(config.streamed()){
                const auto quota=hotBudget.update(true,std::max(end,allocated));
                active=std::make_unique<ActiveWeights>(gpu,withDraft,quota,config);
                hotBudget.slots=std::min(active->cache->quota,HotBudget::full);
                if(hotBudget.adaptive){
                    auto &c=*active->cache;
                    const unsigned maxDraft=c.quant==Quant::Q4 ? 64u : 128u;
                    if(active->proposer && c.quota>=16) active->proposer->resize(gpu,maxDraft);
                    const size_t fixed=boundBytes()-c.retainedBytes();
                    const unsigned expanded=hotBudget.chooseMetal(true,std::max(end,allocated),fixed,c.slotBytes,c.quota,0,c.unallocatedExtendedBytes());
                    if(expanded!=c.quota) c.resize(gpu,expanded);
                    if(active->proposer){
                        const unsigned wantDraft=c.quota>=32?maxDraft:c.quota>=16?64:c.quota>=8?32:0;
                        if(wantDraft!=active->proposer->capacity) active->proposer->resize(gpu,wantDraft);
                    }
                }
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
    void rest(bool retain=false,bool keepStreamed=false){
        adaptiveCache=false;
        if(!retain || (config.streamed() && !keepStreamed)) active.reset();
        if(keepStreamed && retain) {
            if(active && active->cache) active->cache->parkVolatile();
            if(active && active->proposer) active->proposer->parkVolatile();
            return;
        }
        if(parked) return;
        // Every command has finished. Permit the kernel to reclaim these
        // buffers at any time, even if this chat sits open in the background.
        for(id<MTLBuffer> b in gpu.buffers) [b setPurgeableState:MTLPurgeableStateVolatile];
        parked=true;
    }
    void trim(unsigned end){
        auto &cache=active->cache;
        const size_t ownVol=(cache?cache->volatileBytes():0)+(active->proposer?active->proposer->volatileBytes():0);
        unsigned quota=hotBudget.update(false,std::max(end,allocated),ownVol);
        if(!cache){
            if(hotBudget.level!=1 || hotBudget.headroom<512*HotBudget::MiB)
                throw ResourcePause("Preloaded weights released under memory pressure. Try Hybrid.");
            return;
        }
        size_t growth=0;
        if(end>allocated) {
            const size_t rows=kvSize(end)-allocated;
            growth=(withDraft?11u:10u)*sizeof(float)*
                (rows*512+(ctx>2051 ? rows/4*64+(!allocated?(rawRows+MaxBatch-1)*128:0) : 0));
        }
        const size_t fixed=boundBytes()-cache->retainedBytes();
        const unsigned purges=cache->recentPurges;
        cache->recentPurges=0;
        const unsigned desired=hotBudget.adaptive
            ? hotBudget.chooseMetal(false,std::max(end,allocated),fixed+growth,cache->slotBytes,cache->quota,purges,cache->unallocatedExtendedBytes())
            : quota;
        if(desired!=cache->quota){
            cache->resize(gpu,desired);
            hotBudget.slots=std::min(cache->quota,HotBudget::full);
        }
        if(active->proposer){
            const unsigned maxDraft=cache->quant==Quant::Q4 ? 64u : 128u;
            const unsigned wantDraft=cache->quota>=32?maxDraft:cache->quota>=16?64:cache->quota>=8?32:0;
            if(wantDraft!=active->proposer->capacity) active->proposer->resize(gpu,wantDraft);
        }
        if(adaptiveCache && cache->quota<=HotBudget::full){
            cache->rebalance(hotBudget,boundBytes()+growth);
        }
    }
    size_t boundBytes() const {
        size_t bytes=active->model.boundBytes;
        for(id<MTLBuffer> b in gpu.buffers) bytes+=b.length;
        if(!active->cache) return bytes;
        auto &c=*active->cache;
        bytes+=c.gates.length+c.ups.length+c.downs.length;
        bytes+=c.retainedBytes();
        if(active->proposer) bytes+=active->proposer->bytes();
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
    void hc(const Weights::HCWeights &w,Buffer res,unsigned n,Buffer loDst,Buffer mixDst){
        gpu.runPipe(gpu.fast.group_norm,128,n,{res,w.norm,x});
        gpu.mv(w.down,x,loDst,n);
        gpu.runPipe(gpu.fast.hc_low,256,n,{loDst,low},{w.down.rows,0});
        gpu.mv(w.up,low,gate,n);
        gpu.runPipe(gpu.fast.hc_mix,128,16*n,{x,gate,mixDst});
    }
    void hc(const Weights::HCWeights &w,Buffer res,unsigned n){
        hc(w,res,n,lo,mix);
    }

    void engram(unsigned n, unsigned pos, Buffer inBuf, Buffer hidBuf){
        auto &w=active->model.lw[1];
        gpu.mv(w.pleKey,inBuf,pleKey,n);
        gpu.mv(w.pleValue,inBuf,pleVal,n);
        gpu.runPipe(gpu.fast.ple_gate,128,n,{hidBuf,pleKey,pleVal,w.pleNormQuery,w.pleNormKey,
                w.pleNormConv,pleGated,pleHist},{pos,n});
        gpu.runPipe(gpu.fast.ple_conv,128,64*n,{hidBuf,pleGated,pleHist,w.pleConv1d},{pos,n});
    }
    void engram(unsigned n, unsigned pos){
        engram(n,pos,input,hidden);
    }

    void block(unsigned layer,Buffer res,unsigned pos,unsigned n,bool kvOnly=false) {
        auto &w=active->model.lw[layer];
        Cache &c=cache[layer];
        Pair meta={pos,n};
        hc(w.hcAttn,res,n);
        Buffer loAttn=lo;
        if(layer<40 && layer%4!=3) {
            gpu.mv(w.attnQkvGate,mix,z,n);
            gpu.mv(w.ssmBetaAlpha,mix,ba,n);
            gpu.runPipe(gpu.fast.gdn_prep,32,64*n,{z,ba,w.ssmConv1d,w.ssmA,
                        w.ssmDtBias,c.conv,c.gdn[bank]},meta);
            gpu.runPipe(gpu.fast.gdn_step_single,128,1024,{c.gdn[bank],c.state,attention,c.gdn[1-bank]},{replay,n},1,1,true,3);
            gpu.runPipe(gpu.fast.gdn_gate,32,32*n,{attention,z,w.ssmNorm},meta);
            gpu.mv(w.ssmOut,attention,y,n);
        } else {
            const bool fusedMtp=(layer==40 && !kvOnly && n>1);
            if(ctx>2051) {
                gpu.mv(w.idxKProj,mix,c.raw.add((pos%rawRows)*128*4),n);
                bool sparse=(pos+n>2051);
                if(sparse) gpu.mv(w.idxQProj,mix,iq,n);
                if(!visuals.empty())
                    gpu.runPipe(gpu.fast.qsa_prepare_ring_vision,160,n,{c.raw,iq,w.idxKNorm,w.idxQNorm,c.pool,coordinates},meta,1,1,true,5);
                else gpu.runPipe(gpu.fast.qsa_prepare_ring,160,n,{c.raw,iq,w.idxKNorm,w.idxQNorm,c.pool},meta);
                if(sparse && !kvOnly){
                    if(fusedMtp){
                        const Pair lastMeta={pos+n-1,1};
                        gpu.runPipe(gpu.fast.qsa_score,256,(pos+n+31)/32,{c.pool,iq.add((n-1)*512*4),scores},lastMeta,1);
                        gpu.runPipe(gpu.fast.qsa_select,256,1,{scores,selected},lastMeta);
                    } else {
                        gpu.runPipe(gpu.fast.qsa_score,256,(pos+n+31)/32,{c.pool,iq,scores},meta,n);
                        gpu.runPipe(gpu.fast.qsa_select,256,n,{scores,selected},meta);
                    }
                }
            }
            gpu.mv(w.attnK,mix,k,n); gpu.mv(w.attnV,mix,v,n);
            if(fusedMtp){
                // Populate KV cache for the catch-up prefix, then run full attention + MoE for the last token only.
                const unsigned prefix=n-1;
                const Pair prefixMeta={pos,prefix};
                if(!visuals.empty())
                    gpu.runPipe(gpu.fast.attn_prep_vision,32,2*prefix,{z,k,v,w.attnQNorm,w.attnKNorm,c.k,c.v,coordinates},prefixMeta,1,1,true,7);
                else gpu.runPipe(gpu.fast.attn_prep,32,2*prefix,{z,k,v,w.attnQNorm,w.attnKNorm,c.k,c.v},prefixMeta);
                pos+=prefix; n=1; meta={pos,1};
                res=res.add(prefix*8192*4);
                loAttn=lo.add(prefix*260*4);
                Buffer mixLast=mix.add(prefix*2048*4);
                Buffer kLast=k.add(prefix*512*4), vLast=v.add(prefix*512*4);
                gpu.mv(w.attnQ,mixLast,z,1);
                if(!visuals.empty())
                    gpu.runPipe(gpu.fast.attn_prep_vision,32,18,{z,kLast,vLast,w.attnQNorm,w.attnKNorm,c.k,c.v,coordinates},meta,1,1,true,7);
                else gpu.runPipe(gpu.fast.attn_prep,32,18,{z,kLast,vLast,w.attnQNorm,w.attnKNorm,c.k,c.v},meta);
            } else {
                if(!kvOnly) gpu.mv(w.attnQ,mix,z,n);
                if(!visuals.empty())
                    gpu.runPipe(gpu.fast.attn_prep_vision,32,(kvOnly?2:18)*n,{z,k,v,w.attnQNorm,w.attnKNorm,c.k,c.v,coordinates},meta,1,1,true,7);
                else gpu.runPipe(gpu.fast.attn_prep,32,(kvOnly?2:18)*n,{z,k,v,w.attnQNorm,w.attnKNorm,c.k,c.v},meta);
                if(kvOnly) return;
            }
            gpu.runPipe(gpu.fast.attn_step,256,16*n,{z,c.k,c.v,attention,selected},meta);
            gpu.mv(w.attnOutput,attention,y,n);
        }
        gpu.runPipe(gpu.fast.inject,128,64*n,{res,y,loAttn});
        hc(w.hcFfn,res,n);
        gpu.runPipe(gpu.fast.moe_router,128,65,{mix,w.ffnGateInp,w.ffnGateInpSh,router},{},n);
        // Hybrid needs the CPU router IDs to stage weights. With the core
        // preloaded Metal can index all 256 experts without a round trip.
        if(active->cache){
            gpu.runPipe(gpu.fast.moe_top8,32,n,{router,experts,coeff});
            gpu.finish();
            active->cache->releaseVolatileLayer();
        }else gpu.runPipe(gpu.fast.moe_top8_direct,32,n,{router,experts,coeff,routeError});
        if(layer==40) {
            if(n!=1) throw runtime_error("Invalid MTP proposal size");
            if(active->cache){
                active->proposer->gatherOverlapped(gpu,*active->cache,experts,
                    [&](Buffer g,Buffer u,Quad mask){
                        gpu.runPipeMasked(gpu.fast.mtp_gate_up_masked,64,128,{mix,g,u,w.ffnGateSh,
                                    w.ffnUpSh,mid,experts},mask,9,1);
                    },
                    [&](Buffer d,Quad mask){
                        gpu.runPipeMasked(gpu.fast.mtp_down_masked,64,256,{mid,d,w.ffnDownSh,
                                    proj,experts},mask,9,1);
                    });
            } else {
                gpu.runPipe(gpu.fast.mtp_gate_up_cached,64,128,{mix,w.ffnGateExps,w.ffnUpExps,
                            w.ffnGateSh,w.ffnUpSh,mid,experts},{},9,1,false);
                gpu.runPipe(gpu.fast.mtp_down_cached,64,256,{mid,w.ffnDownExps,w.ffnDownSh,
                            proj,experts},{},9,1,false);
            }
        } else if(!active->cache){
            const int qi=int(config.quant);
            if(n>1 && n<=MaxBatch && gpu.fast.moe_shared_gate_up[n-1]){
                // Read shared expert Q8_0 weights once across all n tokens.
                gpu.runPipe(gpu.fast.moe_shared_gate_up[n-1],64,128,{mix,w.ffnGateSh,w.ffnUpSh,mid},{},1,1,false);
                gpu.runPipe(gpu.fast.moe_shared_down[n-1],64,256,{mid,w.ffnDownSh,proj},{},1,1,false);
                gpu.runPipe(gpu.fast.moe_gate_up[qi],64,128,
                        {mix,experts,w.ffnGateExps,w.ffnUpExps,w.ffnGateSh,w.ffnUpSh,mid},{},8,n,false);
                gpu.runPipe(gpu.fast.moe_down[qi],64,256,
                        {mid,experts,w.ffnDownExps,w.ffnDownSh,proj},{},8,n,false);
            } else {
                gpu.runPipe(gpu.fast.moe_gate_up[qi],64,128,
                        {mix,experts,w.ffnGateExps,w.ffnUpExps,w.ffnGateSh,w.ffnUpSh,mid},{},9,n,false);
                gpu.runPipe(gpu.fast.moe_down[qi],64,256,
                        {mid,experts,w.ffnDownExps,w.ffnDownSh,proj},{},9,n,false);
            }
        } else {
            auto &cache=*active->cache;
            const int qi=int(config.quant);
            auto gatePipe=gpu.fast.moe_gate_up_v2[qi];
            auto downPipe=gpu.fast.moe_down_v2[qi];
            const bool splitShared=(n>1 && n<=MaxBatch && gpu.fast.moe_shared_gate_up[n-1]);
            cache.gatherOverlapped(gpu,layer,experts,n,
                [&](Quad mask){
                    if(splitShared && mask.z){
                        gpu.runPipe(gpu.fast.moe_shared_gate_up[n-1],64,128,{mix,w.ffnGateSh,w.ffnUpSh,mid},{},1,1,false);
                        mask.z=0;
                    }
                    if(mask.x || mask.y || mask.z)
                        gpu.runPipeMasked(gatePipe,64,128,{mix,experts,Buffer{cache.gates},
                                    Buffer{cache.ups},w.ffnGateSh,w.ffnUpSh,mid,
                                    cache.retained(layer,0),cache.retained(layer,1),cache.retained(layer,2),
                                    cache.retained(layer,3),cache.retained(layer,4),cache.retained(layer,5),
                                    cache.retained(layer,6),cache.retained(layer,7),cache.retained(layer,8),
                                    cache.retained(layer,9)},mask,splitShared?8u:9u,n);
                },
                [&](Quad mask){
                    if(splitShared && mask.z){
                        gpu.runPipe(gpu.fast.moe_shared_down[n-1],64,256,{mid,w.ffnDownSh,proj},{},1,1,false);
                        mask.z=0;
                    }
                    if(mask.x || mask.y || mask.z)
                        gpu.runPipeMasked(downPipe,64,256,{mid,experts,Buffer{cache.downs},
                                    w.ffnDownSh,proj,
                                    cache.retained(layer,0),cache.retained(layer,1),cache.retained(layer,2),
                                    cache.retained(layer,3),cache.retained(layer,4),cache.retained(layer,5),
                                    cache.retained(layer,6),cache.retained(layer,7),cache.retained(layer,8),
                                    cache.retained(layer,9)},mask,splitShared?8u:9u,n);
                });
        }
        gpu.runPipe(gpu.fast.moe_sum,128,4,{proj,coeff,y},{},n);
        gpu.runPipe(gpu.fast.inject,128,64*n,{res,y,lo});
    }

    void startBatch(){
        if(routeError.buf) *routeError.data<unsigned>()=0;
        gpu.start();
    }
    void finishBatch(){
        gpu.finish();
        if(active && active->cache) active->cache->releaseVolatileLayer();
        if(active && active->proposer) active->proposer->releaseVolatile();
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
            // Overlap file-backed Engram page faults with Layer 0 on Metal.
            dispatch_group_t pleGroup=nil;
            struct PleJoin {
                dispatch_group_t g;
                ~PleJoin(){ if(g) dispatch_group_wait(g,DISPATCH_TIME_FOREVER); }
            } pleJoin{nil};
            if(active->ple.map.fd>=0){
                pleGroup=dispatch_group_create();
                pleJoin.g=pleGroup;
                const auto *tokPtr=&tokens;
                auto *plePtr=&active->ple;
                float *dst=input.data();
                dispatch_group_async(pleGroup,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
                    plePtr->rows(*tokPtr,pos,n,dst);
                });
            } else {
                active->ple.rows(tokens,pos,n,input.data());
            }
            startBatch();
            for(unsigned i=0;i<40;i++){
                if(i==1){
                    if(pleGroup){
                        // In preloaded Core mode, kick off Layer 0 on GPU while waiting for Engram faults.
                        if(!active->cache){
                            gpu.commit();
                            dispatch_group_wait(pleGroup,DISPATCH_TIME_FOREVER);
                            pleJoin.g=pleGroup=nil;
                            gpu.start();
                        } else {
                            dispatch_group_wait(pleGroup,DISPATCH_TIME_FOREVER);
                            pleJoin.g=pleGroup=nil;
                        }
                    }
                    engram(n,pos);
                }
                block(i,hidden,pos,n);
            }
            if(outputs!=None) {
                unsigned m=outputs==All?n:1;
                hc(model.outHc,hidden.add((n-m)*8192*4),m);
                gpu.mv(model.outWeight,mix,logits,m);
            }
            finishBatch();
        }
    }

    // High-throughput layer-by-layer prefill for prompt chunks up to PrefillMax
    // tokens. Processes Attention/GDN in SGEMM dense tiles (64 tokens for N>=32)
    // with 8-token recurrent/QSA sub-tiles and zero GDN replay, groups all N
    // tokens by routed expert into multi-token SGEMM spans so each expert is
    // read at most once per layer, and batches Layer 40 MTP KV catch-up.
    // Returns false if cancelled; caller rolls back state on cancel or error.
    static constexpr unsigned PrefillMax=2048;
    static constexpr unsigned PrefillTile=64;
    bool prefill(const vector<int> &tokens,unsigned pos,unsigned N,Output outputs,
                 float *lastHidden=nullptr,
                 const std::function<bool()> &cancelled={},
                 const std::function<void(unsigned,unsigned)> &onLayerProgress={}) {
        if(N<1 || N>PrefillMax || pos+N>ctx || tokens.size()<pos+N)
            throw runtime_error("Invalid prefill batch");
        @autoreleasepool {
            if((!active || parked) && resume(pos+N) && pos)
                throw runtime_error("Conversation state must be replayed");
            trim(pos+N);
            checkPressure();
            reserve(pos+N);
            account();
            if(pos && (pos<=prevPos || pos>prevPos+prevN))
                throw runtime_error("Invalid rollback");
            const unsigned firstReplay=pos==0 ? 0 : pos-prevPos+1;
            bank=1-bank;

            // Temporary buffers live only for this prefill chunk and are drained
            // before release so idle and decode memory footprints stay unchanged.
            struct Guard {
                Engine &e;
                dispatch_group_t pleGroup=nil;
                ~Guard(){
                    if(pleGroup) dispatch_group_wait(pleGroup,DISPATCH_TIME_FOREVER);
                    e.gpu.drain();
                    if(e.active && e.active->cache) e.active->cache->releaseVolatileLayer();
                }
            } guard{*this,nil};

            id<MTLBuffer> hiddenBuf=gpu.allocTemp(size_t(N)*8192*4);
            id<MTLBuffer> inputBuf=gpu.allocTemp(size_t(N)*2048*4);
            id<MTLBuffer> mixBuf=gpu.allocTemp(size_t(N)*2048*4);
            id<MTLBuffer> loBuf=gpu.allocTemp(size_t(N)*260*4);
            id<MTLBuffer> yBuf=gpu.allocTemp(size_t(N)*2048*4);
            id<MTLBuffer> expBuf=gpu.allocTemp(size_t(N)*8*4);
            id<MTLBuffer> coeffBuf=gpu.allocTemp(size_t(N)*9*4);
            id<MTLBuffer> midBuf=gpu.allocTemp(size_t(N)*9*512*4);
            id<MTLBuffer> projBuf=gpu.allocTemp(size_t(N)*9*2048*4);
            const size_t groupBytes=size_t(N)*8*sizeof(MoEGroupItem);
            const size_t spanBytes=size_t(N)*8*sizeof(MoEGroupSpan);
            const size_t pairBytes=size_t(N)*8*sizeof(MoETokenSlot);
            id<MTLBuffer> gBuf0=gpu.allocTemp(groupBytes), gBuf1=gpu.allocTemp(groupBytes), hitGBuf=gpu.allocTemp(groupBytes);
            id<MTLBuffer> spBuf0=gpu.allocTemp(spanBytes), spBuf1=gpu.allocTemp(spanBytes), hitSpBuf=gpu.allocTemp(spanBytes);
            id<MTLBuffer> prBuf0=gpu.allocTemp(pairBytes), prBuf1=gpu.allocTemp(pairBytes), hitPrBuf=gpu.allocTemp(pairBytes);

            const bool useTileSgemm=(N>=32 && gpu.fast.q8_sgemm && gpu.fast.bf_sgemm && gpu.fast.moe_router_sgemm);
            const unsigned tileN=useTileSgemm ? std::min(PrefillTile,N) : 0u;
            id<MTLBuffer> txBuf=nil, tloBuf=nil, tlowBuf=nil, tgateBuf=nil, tmixBuf=nil,
                          tzBuf=nil, tbaBuf=nil, tattnBuf=nil, tkBuf=nil, tvBuf=nil, tyBuf=nil, trouterBuf=nil, tgdnBuf=nil;
            if(useTileSgemm){
                txBuf=gpu.allocTemp(size_t(tileN)*8192*4);
                tloBuf=gpu.allocTemp(size_t(tileN)*260*4);
                tlowBuf=gpu.allocTemp(size_t(tileN)*256*4);
                tgateBuf=gpu.allocTemp(size_t(tileN)*8192*4);
                tmixBuf=gpu.allocTemp(size_t(tileN)*2048*4);
                tzBuf=gpu.allocTemp(size_t(tileN)*12288*4);
                tbaBuf=gpu.allocTemp(size_t(tileN)*64*4);
                tattnBuf=gpu.allocTemp(size_t(tileN)*4096*4);
                tkBuf=gpu.allocTemp(size_t(tileN)*512*4);
                tvBuf=gpu.allocTemp(size_t(tileN)*512*4);
                tyBuf=gpu.allocTemp(size_t(tileN)*2048*4);
                trouterBuf=gpu.allocTemp(size_t(tileN)*257*4);
                tgdnBuf=gpu.allocTemp(size_t(tileN)*8256*4);
            }
            Buffer tX{txBuf}, tLo{tloBuf}, tLow{tlowBuf}, tGate{tgateBuf}, tMix{tmixBuf},
                   tZ{tzBuf}, tBa{tbaBuf}, tAttn{tattnBuf}, tK{tkBuf}, tV{tvBuf}, tY{tyBuf}, tRouter{trouterBuf}, tGdn{tgdnBuf};

            auto hcTile=[&](const Weights::HCWeights &hw,Buffer res,unsigned tn,Buffer loDst,Buffer mixDst){
                gpu.runPipe(gpu.fast.group_norm,128,tn,{res,hw.norm,tX});
                gpu.gemm(hw.down,tX,loDst,tn);
                gpu.runPipe(gpu.fast.hc_low,256,tn,{loDst,tLow},{hw.down.rows,0});
                gpu.gemm(hw.up,tLow,tGate,tn);
                gpu.runPipe(gpu.fast.hc_mix,128,16*tn,{tX,tGate,mixDst});
            };

            Buffer hiddenAll{hiddenBuf}, inputAll{inputBuf}, mixAll{mixBuf}, loAll{loBuf},
                   yAll{yBuf}, expertsAll{expBuf}, coeffAll{coeffBuf}, midAll{midBuf}, projAll{projBuf};
            Buffer groupBuf[2]={Buffer{gBuf0},Buffer{gBuf1}};
            Buffer spanBuf[2]={Buffer{spBuf0},Buffer{spBuf1}};
            Buffer pairBuf[2]={Buffer{prBuf0},Buffer{prBuf1}};
            Buffer hitGroupBuf{hitGBuf}, hitSpanBuf{hitSpBuf}, hitPairBuf{hitPrBuf};

            auto &model=active->model;
            embed(tokens.data()+pos,pos,N,hiddenAll);
            if(active->ple.map.fd>=0){
                guard.pleGroup=dispatch_group_create();
                const auto *tokPtr=&tokens;
                auto *plePtr=&active->ple;
                float *dst=inputAll.data();
                dispatch_group_async(guard.pleGroup,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
                    plePtr->rows(*tokPtr,pos,N,dst);
                });
            } else {
                active->ple.rows(tokens,pos,N,inputAll.data());
            }

            const int qi=int(config.quant);
            vector<uint32_t> pairToken, pairSlot;
            if(!active->cache){
                pairToken.resize(size_t(N)*8);
                pairSlot.resize(size_t(N)*8);
            }

            startBatch();
            for(unsigned layer=0;layer<40;++layer){
                if(cancelled && cancelled()) return false;
                if(layer==1){
                    if(guard.pleGroup){
                        if(!active->cache){
                            gpu.commit();
                            dispatch_group_wait(guard.pleGroup,DISPATCH_TIME_FOREVER);
                            guard.pleGroup=nil;
                            gpu.start();
                        } else {
                            dispatch_group_wait(guard.pleGroup,DISPATCH_TIME_FOREVER);
                            guard.pleGroup=nil;
                        }
                    }
                    if(useTileSgemm){
                        auto &w1=model.lw[1];
                        for(unsigned t=0;t<N;t+=tileN){
                            const unsigned tn=std::min(tileN,N-t);
                            Buffer inSlice=inputAll.add(size_t(t)*2048*4);
                            Buffer hidSlice=hiddenAll.add(size_t(t)*8192*4);
                            // Reuse tX (tileN*8192) as pleKey, tY (tileN*2048) as pleVal, tGate (tileN*8192) as pleGated.
                            gpu.gemm(w1.pleKey,inSlice,tX,tn);
                            gpu.gemm(w1.pleValue,inSlice,tY,tn);
                            for(unsigned s=0;s<tn;s+=MaxBatch){
                                unsigned sn=std::min(MaxBatch,tn-s);
                                gpu.runPipe(gpu.fast.ple_gate,128,sn,
                                    {hidSlice.add(size_t(s)*8192*4),tX.add(size_t(s)*8192*4),tY.add(size_t(s)*2048*4),
                                     w1.pleNormQuery,w1.pleNormKey,w1.pleNormConv,tGate.add(size_t(s)*8192*4),pleHist},
                                    {pos+t+s,sn});
                                gpu.runPipe(gpu.fast.ple_conv,128,64*sn,
                                    {hidSlice.add(size_t(s)*8192*4),tGate.add(size_t(s)*8192*4),pleHist,w1.pleConv1d},
                                    {pos+t+s,sn});
                            }
                        }
                    } else {
                        for(unsigned t=0;t<N;t+=MaxBatch){
                            unsigned tn=std::min(MaxBatch,N-t);
                            engram(tn,pos+t,inputAll.add(size_t(t)*2048*4),hiddenAll.add(size_t(t)*8192*4));
                        }
                    }
                }
                auto &w=model.lw[layer];
                Cache &c=cache[layer];
                if(useTileSgemm){
                    for(unsigned t=0;t<N;t+=tileN){
                        const unsigned tn=std::min(tileN,N-t);
                        Buffer resTile=hiddenAll.add(size_t(t)*8192*4);
                        hcTile(w.hcAttn,resTile,tn,tLo,tMix);
                        if(layer%4!=3){
                            gpu.gemm(w.attnQkvGate,tMix,tZ,tn);
                            gpu.gemm(w.ssmBetaAlpha,tMix,tBa,tn);
                            // Prepare GDN conv inputs in 8-token sub-tiles (safe for the 16-row conv ring),
                            // then advance GDN state across all tn tokens in a single register-resident pass.
                            for(unsigned s=0;s<tn;s+=MaxBatch){
                                const unsigned sn=std::min(MaxBatch,tn-s);
                                gpu.runPipe(gpu.fast.gdn_prep,32,64*sn,
                                    {tZ.add(size_t(s)*12288*4),tBa.add(size_t(s)*64*4),w.ssmConv1d,w.ssmA,
                                     w.ssmDtBias,c.conv,tGdn.add(size_t(s)*8256*4)},{pos+t+s,sn});
                            }
                            gpu.runPipe(gpu.fast.gdn_step_prefill,128,1024,
                                {tGdn,c.state,tAttn,c.gdn[1-bank]},
                                {t==0?firstReplay:2u,tn},1,1,true,3);
                            gpu.runPipe(gpu.fast.gdn_gate,32,32*tn,{tAttn,tZ,w.ssmNorm},{pos+t,tn});
                            gpu.gemm(w.ssmOut,tAttn,tY,tn);
                        } else {
                            gpu.gemm(w.attnK,tMix,tK,tn);
                            gpu.gemm(w.attnV,tMix,tV,tn);
                            gpu.gemm(w.attnQ,tMix,tZ,tn);
                            if(pos+t+tn<=2051){
                                // Dense attention: populate QSA ring in 8-token sub-tiles if ctx>2051,
                                // and run attn_prep + attn_step over the whole tile in one dispatch.
                                if(ctx>2051){
                                    for(unsigned s=0;s<tn;s+=MaxBatch){
                                        const unsigned sn=std::min(MaxBatch,tn-s);
                                        const unsigned spos=pos+t+s;
                                        gpu.mv(w.idxKProj,tMix.add(size_t(s)*2048*4),c.raw.add((spos%rawRows)*128*4),sn);
                                        if(!visuals.empty())
                                            gpu.runPipe(gpu.fast.qsa_prepare_ring_vision,160,sn,
                                                        {c.raw,iq,w.idxKNorm,w.idxQNorm,c.pool,coordinates},{spos,sn},1,1,true,5);
                                        else gpu.runPipe(gpu.fast.qsa_prepare_ring,160,sn,
                                                         {c.raw,iq,w.idxKNorm,w.idxQNorm,c.pool},{spos,sn});
                                    }
                                }
                                const Pair tmeta={pos+t,tn};
                                if(!visuals.empty())
                                    gpu.runPipe(gpu.fast.attn_prep_vision,32,18*tn,
                                                {tZ,tK,tV,w.attnQNorm,w.attnKNorm,c.k,c.v,coordinates},tmeta,1,1,true,7);
                                else gpu.runPipe(gpu.fast.attn_prep,32,18*tn,
                                                 {tZ,tK,tV,w.attnQNorm,w.attnKNorm,c.k,c.v},tmeta);
                                gpu.runPipe(gpu.fast.attn_step,256,16*tn,{tZ,c.k,c.v,tAttn,selected},tmeta);
                            } else {
                                for(unsigned s=0;s<tn;s+=MaxBatch){
                                    const unsigned sn=std::min(MaxBatch,tn-s);
                                    const unsigned spos=pos+t+s;
                                    const Pair smeta={spos,sn};
                                    Buffer subMix=tMix.add(size_t(s)*2048*4);
                                    if(ctx>2051){
                                        gpu.mv(w.idxKProj,subMix,c.raw.add((spos%rawRows)*128*4),sn);
                                        bool sparse=(spos+sn>2051);
                                        if(sparse) gpu.mv(w.idxQProj,subMix,iq,sn);
                                        if(!visuals.empty())
                                            gpu.runPipe(gpu.fast.qsa_prepare_ring_vision,160,sn,
                                                        {c.raw,iq,w.idxKNorm,w.idxQNorm,c.pool,coordinates},smeta,1,1,true,5);
                                        else gpu.runPipe(gpu.fast.qsa_prepare_ring,160,sn,
                                                         {c.raw,iq,w.idxKNorm,w.idxQNorm,c.pool},smeta);
                                        if(sparse){
                                            gpu.runPipe(gpu.fast.qsa_score,256,(spos+sn+31)/32,{c.pool,iq,scores},smeta,sn);
                                            gpu.runPipe(gpu.fast.qsa_select,256,sn,{scores,selected},smeta);
                                        }
                                    }
                                    Buffer subZ=tZ.add(size_t(s)*8192*4);
                                    Buffer subK=tK.add(size_t(s)*512*4), subV=tV.add(size_t(s)*512*4);
                                    Buffer subAttn=tAttn.add(size_t(s)*4096*4);
                                    if(!visuals.empty())
                                        gpu.runPipe(gpu.fast.attn_prep_vision,32,18*sn,
                                                    {subZ,subK,subV,w.attnQNorm,w.attnKNorm,c.k,c.v,coordinates},smeta,1,1,true,7);
                                    else gpu.runPipe(gpu.fast.attn_prep,32,18*sn,
                                                     {subZ,subK,subV,w.attnQNorm,w.attnKNorm,c.k,c.v},smeta);
                                    gpu.runPipe(gpu.fast.attn_step,256,16*sn,{subZ,c.k,c.v,subAttn,selected},smeta);
                                }
                            }
                            gpu.gemm(w.attnOutput,tAttn,tY,tn);
                        }
                        gpu.runPipe(gpu.fast.inject,128,64*tn,{resTile,tY,tLo});
                        Buffer loTile=loAll.add(size_t(t)*260*4);
                        Buffer mixTile=mixAll.add(size_t(t)*2048*4);
                        hcTile(w.hcFfn,resTile,tn,loTile,mixTile);
                        gpu.runPipe(gpu.fast.moe_router_sgemm,128,9,
                                    {mixTile,w.ffnGateInp,w.ffnGateInpSh,tRouter},{tn,0},(tn+31)/32,1);
                        Buffer expTile=expertsAll.add(size_t(t)*8*4);
                        Buffer coeffTile=coeffAll.add(size_t(t)*9*4);
                        if(active->cache)
                            gpu.runPipe(gpu.fast.moe_top8,32,tn,{tRouter,expTile,coeffTile});
                        else
                            gpu.runPipe(gpu.fast.moe_top8_direct,32,tn,{tRouter,expTile,coeffTile,routeError});
                    }
                } else {
                    for(unsigned t=0;t<N;t+=MaxBatch){
                        const unsigned tn=std::min(MaxBatch,N-t);
                        const unsigned tpos=pos+t;
                        const Pair meta={tpos,tn};
                        Buffer resTile=hiddenAll.add(size_t(t)*8192*4);
                        hc(w.hcAttn,resTile,tn);
                        if(layer%4!=3){
                            gpu.mv(w.attnQkvGate,mix,z,tn);
                            gpu.mv(w.ssmBetaAlpha,mix,ba,tn);
                            gpu.runPipe(gpu.fast.gdn_prep,32,64*tn,{z,ba,w.ssmConv1d,w.ssmA,
                                        w.ssmDtBias,c.conv,c.gdn[bank]},meta);
                            gpu.runPipe(gpu.fast.gdn_step_prefill,128,1024,
                                        {c.gdn[bank],c.state,attention,c.gdn[1-bank]},
                                        {t==0?firstReplay:2u,tn},1,1,true,3);
                            gpu.runPipe(gpu.fast.gdn_gate,32,32*tn,{attention,z,w.ssmNorm},meta);
                            gpu.mv(w.ssmOut,attention,y,tn);
                        } else {
                            if(ctx>2051){
                                gpu.mv(w.idxKProj,mix,c.raw.add((tpos%rawRows)*128*4),tn);
                                bool sparse=(tpos+tn>2051);
                                if(sparse) gpu.mv(w.idxQProj,mix,iq,tn);
                                if(!visuals.empty())
                                    gpu.runPipe(gpu.fast.qsa_prepare_ring_vision,160,tn,
                                                {c.raw,iq,w.idxKNorm,w.idxQNorm,c.pool,coordinates},meta,1,1,true,5);
                                else gpu.runPipe(gpu.fast.qsa_prepare_ring,160,tn,
                                                 {c.raw,iq,w.idxKNorm,w.idxQNorm,c.pool},meta);
                                if(sparse){
                                    gpu.runPipe(gpu.fast.qsa_score,256,(tpos+tn+31)/32,{c.pool,iq,scores},meta,tn);
                                    gpu.runPipe(gpu.fast.qsa_select,256,tn,{scores,selected},meta);
                                }
                            }
                            gpu.mv(w.attnK,mix,k,tn);
                            gpu.mv(w.attnV,mix,v,tn);
                            gpu.mv(w.attnQ,mix,z,tn);
                            if(!visuals.empty())
                                gpu.runPipe(gpu.fast.attn_prep_vision,32,18*tn,
                                            {z,k,v,w.attnQNorm,w.attnKNorm,c.k,c.v,coordinates},meta,1,1,true,7);
                            else gpu.runPipe(gpu.fast.attn_prep,32,18*tn,
                                             {z,k,v,w.attnQNorm,w.attnKNorm,c.k,c.v},meta);
                            gpu.runPipe(gpu.fast.attn_step,256,16*tn,{z,c.k,c.v,attention,selected},meta);
                            gpu.mv(w.attnOutput,attention,y,tn);
                        }
                        gpu.runPipe(gpu.fast.inject,128,64*tn,{resTile,y,lo});
                        Buffer loTile=loAll.add(size_t(t)*260*4);
                        Buffer mixTile=mixAll.add(size_t(t)*2048*4);
                        hc(w.hcFfn,resTile,tn,loTile,mixTile);
                        gpu.runPipe(gpu.fast.moe_router,128,65,{mixTile,w.ffnGateInp,w.ffnGateInpSh,router},{},tn);
                        Buffer expTile=expertsAll.add(size_t(t)*8*4);
                        Buffer coeffTile=coeffAll.add(size_t(t)*9*4);
                        if(active->cache)
                            gpu.runPipe(gpu.fast.moe_top8,32,tn,{router,expTile,coeffTile});
                        else
                            gpu.runPipe(gpu.fast.moe_top8_direct,32,tn,{router,expTile,coeffTile,routeError});
                    }
                }
                gpu.finish();
                if(layer==1){ inputBuf=nil; inputAll={}; }
                if(active->cache){
                    active->cache->releaseVolatileLayer();
                    if(cancelled && cancelled()) return false;
                    if(!active->cache->prefillLayer(gpu,layer,expertsAll.data<unsigned>(),N,
                            mixAll,midAll,projAll,groupBuf,hitGroupBuf,spanBuf,pairBuf,hitSpanBuf,hitPairBuf,w,cancelled))
                        return false;
                } else {
                    if(routeError.buf && *routeError.data<unsigned>())
                        throw runtime_error("Invalid router result");
                    const unsigned *ids=expertsAll.data<unsigned>();
                    unsigned counts[256]={};
                    for(unsigned t=0;t<N;++t)
                        for(unsigned r=0;r<8;++r){
                            unsigned id=ids[t*8+r];
                            if(id>=256) throw runtime_error("Invalid router result");
                            ++counts[id];
                        }
                    unsigned offsets[257]={};
                    for(unsigned e=0;e<256;++e) offsets[e+1]=offsets[e]+counts[e];
                    unsigned cursor[256];
                    std::copy_n(offsets,256,cursor);
                    for(unsigned t=0;t<N;++t)
                        for(unsigned r=0;r<8;++r){
                            unsigned id=ids[t*8+r];
                            unsigned kk=cursor[id]++;
                            pairToken[kk]=t;
                            pairSlot[kk]=t*9+r;
                        }
                    const bool useMoESgemm=(N>=32 && gpu.fast.moe_span_gate_up[qi] && gpu.fast.moe_span_down[qi]);
                    auto *spans=spanBuf[0].data<MoEGroupSpan>();
                    auto *pairs=pairBuf[0].data<MoETokenSlot>();
                    auto *items=groupBuf[0].data<MoEGroupItem>();
                    unsigned spanCount=0, pairOff=0, itemCount=0;
                    for(unsigned e=0;e<256;++e){
                        if(!counts[e]) continue;
                        if(useMoESgemm && counts[e]>=4){
                            for(unsigned p=offsets[e];p<offsets[e+1];p+=32){
                                unsigned sc=std::min(32u,offsets[e+1]-p);
                                if(sc>=4){
                                    spans[spanCount++]={e,pairOff,sc,0};
                                    for(unsigned q=0;q<sc;++q)
                                        pairs[pairOff++]={pairToken[p+q],pairSlot[p+q]};
                                } else {
                                    for(unsigned q=0;q<sc;++q)
                                        items[itemCount++]={e,pairToken[p+q],pairSlot[p+q]};
                                }
                            }
                        } else {
                            for(unsigned p=offsets[e];p<offsets[e+1];++p)
                                items[itemCount++]={e,pairToken[p],pairSlot[p]};
                        }
                    }
                    gpu.start();
                    if(N>=32 && gpu.fast.moe_shared_gate_up_sgemm && gpu.fast.moe_shared_down_sgemm){
                        const unsigned nTiles=(N+31)/32;
                        gpu.runPipe(gpu.fast.moe_shared_gate_up_sgemm,128,16,
                                {mixAll,w.ffnGateSh,w.ffnUpSh,midAll},{N,0},nTiles,1);
                        gpu.runPipe(gpu.fast.moe_shared_down_sgemm,128,32,
                                {midAll,w.ffnDownSh,projAll},{N,0},nTiles,1);
                    } else {
                        for(unsigned t=0;t<N;t+=MaxBatch){
                            unsigned b=std::min(MaxBatch,N-t);
                            gpu.runPipe(gpu.fast.moe_shared_gate_up[b-1],64,128,
                                    {mixAll.add(size_t(t)*2048*4),w.ffnGateSh,w.ffnUpSh,midAll.add(size_t(t)*9*512*4)},
                                    {},1,1,false);
                            gpu.runPipe(gpu.fast.moe_shared_down[b-1],64,256,
                                    {midAll.add(size_t(t)*9*512*4),w.ffnDownSh,projAll.add(size_t(t)*9*2048*4)},
                                    {},1,1,false);
                        }
                    }
                    if(spanCount){
                        gpu.runPipe(gpu.fast.moe_span_gate_up[qi],128,16,
                                {mixAll,spanBuf[0],pairBuf[0],w.ffnGateExps,w.ffnUpExps,midAll},{},spanCount,1,false);
                        gpu.runPipe(gpu.fast.moe_span_down[qi],128,32,
                                {midAll,spanBuf[0],pairBuf[0],w.ffnDownExps,projAll},{},spanCount,1,false);
                    }
                    if(itemCount){
                        gpu.runPipe(gpu.fast.moe_group_gate_up[qi],64,128,
                                {mixAll,groupBuf[0],w.ffnGateExps,w.ffnUpExps,midAll},{},itemCount,1,false);
                        gpu.runPipe(gpu.fast.moe_group_down[qi],64,256,
                                {midAll,groupBuf[0],w.ffnDownExps,projAll},{},itemCount,1,false);
                    }
                }
                gpu.runPipe(gpu.fast.moe_sum,128,4,{projAll,coeffAll,yAll},{},N);
                gpu.runPipe(gpu.fast.inject,128,64*N,{hiddenAll,yAll,loAll});
                if(onLayerProgress && ((layer&3)==3 || layer==39)) onLayerProgress(layer+1,40);
            }
            if(outputs!=None){
                if(outputs==Last){
                    hc(model.outHc,hiddenAll.add(size_t(N-1)*8192*4),1);
                    gpu.mv(model.outWeight,mix,logits,1);
                } else {
                    if(N>MaxBatch) throw runtime_error("All-logits output unsupported for large prefill");
                    hc(model.outHc,hiddenAll,N);
                    gpu.mv(model.outWeight,mix,logits,N);
                }
            }
            finishBatch();
            prevPos=pos+N-1;
            prevN=1;
            if(withDraft && lastHidden){
                if(cancelled && cancelled()) return false;
                auto &w40=model.lw[40];
                // Reuse projAll (N * 18432 floats) as embedded token scratch (N * 8192 floats).
                embed(tokens.data()+pos,pos,N,projAll);
                const unsigned firstTile=std::min(MaxBatch,N);
                memcpy(shifted.data(),lastHidden,8192*4);
                if(firstTile>1) memcpy(shifted.data()+8192,hiddenAll.data(),size_t(firstTile-1)*8192*4);
                startBatch();
                if(useTileSgemm){
                    // Use tZ (tileN*12288 >= tileN/2*16384 -> tile of up to 32 tokens) for MTP KV catch-up.
                    const unsigned mtpTile=std::min(32u,tileN);
                    Cache &c40=cache[40];
                    for(unsigned t=0;t<N;t+=mtpTile){
                        const unsigned tn=std::min(mtpTile,N-t);
                        Buffer embBuf=projAll.add(size_t(t)*8192*4);
                        if(t==0){
                            // Position 0 needs lastHidden; run first token or copy into tX.
                            gpu.runPipe(gpu.fast.join_mtp,128,1,{shifted,embBuf,w40.nextnHNorm,w40.nextnENorm,tZ});
                            if(tn>1)
                                gpu.runPipe(gpu.fast.join_mtp,128,tn-1,
                                    {hiddenAll,embBuf.add(8192*4),w40.nextnHNorm,w40.nextnENorm,tZ.add(16384*4)});
                        } else {
                            gpu.runPipe(gpu.fast.join_mtp,128,tn,
                                {hiddenAll.add(size_t(t-1)*8192*4),embBuf,w40.nextnHNorm,w40.nextnENorm,tZ});
                        }
                        // Reuse tGate (tileN*8192) as draftHidden for tn tokens (4*tn rows of width 4096).
                        gpu.gemm(w40.nextnEHProj,tZ,tGate,4*tn);
                        hcTile(w40.hcAttn,tGate,tn,tLo,tMix);
                        gpu.gemm(w40.attnK,tMix,tK,tn);
                        gpu.gemm(w40.attnV,tMix,tV,tn);
                        for(unsigned s=0;s<tn;s+=MaxBatch){
                            const unsigned sn=std::min(MaxBatch,tn-s);
                            const unsigned spos=pos+t+s;
                            const Pair smeta={spos,sn};
                            if(ctx>2051){
                                gpu.mv(w40.idxKProj,tMix.add(size_t(s)*2048*4),c40.raw.add((spos%rawRows)*128*4),sn);
                                if(!visuals.empty())
                                    gpu.runPipe(gpu.fast.qsa_prepare_ring_vision,160,sn,
                                                {c40.raw,iq,w40.idxKNorm,w40.idxQNorm,c40.pool,coordinates},smeta,1,1,true,5);
                                else gpu.runPipe(gpu.fast.qsa_prepare_ring,160,sn,
                                                 {c40.raw,iq,w40.idxKNorm,w40.idxQNorm,c40.pool},smeta);
                            }
                            if(!visuals.empty())
                                gpu.runPipe(gpu.fast.attn_prep_vision,32,2*sn,
                                            {z,tK.add(size_t(s)*512*4),tV.add(size_t(s)*512*4),
                                             w40.attnQNorm,w40.attnKNorm,c40.k,c40.v,coordinates},smeta,1,1,true,7);
                            else gpu.runPipe(gpu.fast.attn_prep,32,2*sn,
                                             {z,tK.add(size_t(s)*512*4),tV.add(size_t(s)*512*4),
                                              w40.attnQNorm,w40.attnKNorm,c40.k,c40.v},smeta);
                        }
                    }
                } else {
                    for(unsigned t=0;t<N;t+=MaxBatch){
                        const unsigned tn=std::min(MaxBatch,N-t);
                        Buffer fromBuf=(t==0) ? shifted : hiddenAll.add(size_t(t-1)*8192*4);
                        Buffer embBuf=projAll.add(size_t(t)*8192*4);
                        gpu.runPipe(gpu.fast.join_mtp,128,tn,{fromBuf,embBuf,w40.nextnHNorm,w40.nextnENorm,paired});
                        for(unsigned kk=0;kk<tn;kk+=2){
                            gpu.mv(w40.nextnEHProj,paired.add(kk*16384*4),
                                   draftHidden.add(kk*8192*4),4*std::min(2u,tn-kk));
                        }
                        block(40,draftHidden,pos+t,tn,true);
                    }
                }
                finishBatch();
                memcpy(lastHidden,hiddenAll.data()+size_t(N-1)*8192,8192*4);
            }
            return true;
        }
    }

    // Run the independent Q8 next-token head. Only its guesses may be shortlisted.
    // Earlier accepted target residuals refresh the proposer's KV cache, including
    // the first position after a correction. No draft logits are returned to users.
    int draft(const int *next,Buffer from,unsigned pos,unsigned n,unsigned shortlist,
              float minGap=0,bool *confident=nullptr,float strongGap=5.f) {
        if(n<1 || n>MaxBatch || !withDraft || pos+n>ctx) throw runtime_error("Invalid draft batch");
        @autoreleasepool {
            auto &model=active->model;
            auto &w=model.lw[40];
            // A proposal can be first to cross a KV allocation boundary.
            if(pos+n>allocated){
                trim(pos+n);
                checkPressure();
                reserve(pos+n);
                account();
            }
            embed(next,pos,n,emb);
            startBatch();
            gpu.runPipe(gpu.fast.join_mtp,128,n,{from,emb,w.nextnHNorm,w.nextnENorm,paired});
            for(unsigned t=0;t<n;t+=2) {
                gpu.mv(w.nextnEHProj,paired.add(t*16384*4),
                       draftHidden.add(t*8192*4),4*std::min(2u,n-t));
            }
            block(40,draftHidden,pos,n,shortlist==0);
            if(shortlist){
                hc(w.hcHead,draftHidden.add((n-1)*8192*4),1);
                gpu.mv(model.outWeight,mix,draftOut,1,shortlist);
            }
            finishBatch();
            if(!shortlist) return -1;
            float *d=draftOut.data();
            auto winner=std::max_element(d,d+shortlist);
            // A speculative row can cost hundreds of SSD reads. If another
            // draft logit is close, leave this step to the target alone.
            if(minGap>0 || confident) {
                const float threshold=*winner-minGap;
                bool strong=true;
                for(auto p=d;p<d+shortlist;++p) if(p!=winner){
                    if(minGap>0 && *p>threshold) return -1;
                    if(confident && *p>*winner-strongGap) strong=false;
                }
                if(confident) *confident=strong;
            }
            return int(winner-d);
        }
    }
};
}
