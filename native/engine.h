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
                    const size_t fixed=boundBytes()-c.retainedBytes();
                    const unsigned expanded=hotBudget.chooseMetal(true,std::max(end,allocated),fixed,c.slotBytes,c.quota,0);
                    if(expanded!=c.quota) c.resize(gpu,expanded);
                    if(active->proposer) active->proposer->resize(gpu,c.quota>=16?64:c.quota>=8?32:0);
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
        if(keepStreamed && retain) return;
        if(parked) return;
        // Every command has finished. Permit the kernel to reclaim these
        // buffers at any time, even if this chat sits open in the background.
        for(id<MTLBuffer> b in gpu.buffers) [b setPurgeableState:MTLPurgeableStateVolatile];
        parked=true;
    }
    void trim(unsigned end){
        auto &cache=active->cache;
        const size_t ownVol=(cache?cache->volatileBytes():0)+(active->proposer?active->proposer->bytes():0);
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
            ? hotBudget.chooseMetal(false,std::max(end,allocated),fixed+growth,cache->slotBytes,cache->quota,purges)
            : quota;
        if(desired!=cache->quota){
            cache->resize(gpu,desired);
            hotBudget.slots=std::min(cache->quota,HotBudget::full);
        }
        if(active->proposer){
            const unsigned wantDraft=cache->quota>=16?64:cache->quota>=8?32:0;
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
    // tokens. Processes Attention/GDN in 8-token tiles with zero GDN replay,
    // groups all N tokens by routed expert so each expert is read at most once
    // per layer (from RAM or coalesced double-buffered SSD reads), and batches
    // Layer 40 MTP KV catch-up into a single command buffer.
    // Returns false if cancelled; caller rolls back state on cancel or error.
    static constexpr unsigned PrefillMax=512;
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
            id<MTLBuffer> gBuf0=gpu.allocTemp(groupBytes);
            id<MTLBuffer> gBuf1=gpu.allocTemp(groupBytes);
            id<MTLBuffer> hitGBuf=gpu.allocTemp(groupBytes);

            Buffer hiddenAll{hiddenBuf}, inputAll{inputBuf}, mixAll{mixBuf}, loAll{loBuf},
                   yAll{yBuf}, expertsAll{expBuf}, coeffAll{coeffBuf}, midAll{midBuf}, projAll{projBuf};
            Buffer groupBuf[2]={Buffer{gBuf0},Buffer{gBuf1}};
            Buffer hitGroupBuf{hitGBuf};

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
                    for(unsigned t=0;t<N;t+=MaxBatch){
                        unsigned tn=std::min(MaxBatch,N-t);
                        engram(tn,pos+t,inputAll.add(size_t(t)*2048*4),hiddenAll.add(size_t(t)*8192*4));
                    }
                }
                auto &w=model.lw[layer];
                Cache &c=cache[layer];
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
                gpu.finish();
                if(layer==1){ inputBuf=nil; inputAll={}; }
                if(active->cache){
                    active->cache->releaseVolatileLayer();
                    if(cancelled && cancelled()) return false;
                    if(!active->cache->prefillLayer(gpu,layer,expertsAll.data<unsigned>(),N,
                            mixAll,midAll,projAll,groupBuf,hitGroupBuf,w,cancelled))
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
                    auto *items=groupBuf[0].data<MoEGroupItem>();
                    unsigned itemCount=0;
                    for(unsigned e=0;e<256;++e){
                        for(unsigned p=offsets[e];p<offsets[e+1];++p)
                            items[itemCount++]={e,pairToken[p],pairSlot[p]};
                    }
                    gpu.start();
                    for(unsigned t=0;t<N;t+=MaxBatch){
                        unsigned b=std::min(MaxBatch,N-t);
                        gpu.runPipe(gpu.fast.moe_shared_gate_up[b-1],64,128,
                                {mixAll.add(size_t(t)*2048*4),w.ffnGateSh,w.ffnUpSh,midAll.add(size_t(t)*9*512*4)},
                                {},1,1,false);
                        gpu.runPipe(gpu.fast.moe_shared_down[b-1],64,256,
                                {midAll.add(size_t(t)*9*512*4),w.ffnDownSh,projAll.add(size_t(t)*9*2048*4)},
                                {},1,1,false);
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
