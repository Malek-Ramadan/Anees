// Exercise the real gather and check each routed slice directly against GGUF.
// The forced eviction targets one test allocation, never another process.
#include "experts.h"
using namespace q4;

static void require(bool ok,const char *message) {
    if(!ok) throw runtime_error(message);
}

static void discard(Reclaimable &storage) {
    int mode=VM_PURGABLE_EMPTY;
    require(storage.address && mach_vm_purgable_control(mach_task_self(),storage.address,
            VM_PURGABLE_SET_STATE,&mode)==KERN_SUCCESS,"Cannot force eviction");
}

static void checkSpareBanks(){
    // Exercise the full layer width with just one layer, including a
    // partial final bank and an OS discard in the middle of the pool.
    using C=ExpertCache;
    C::Spare layer;
    layer.format=ExpertFormat(Quant::Q4);
    int remap[256];
    std::fill_n(remap,256,-1);
    vector<unsigned char> bytes(layer.format.perExpert,0x56);
    auto g=bytes.data(),u=g+layer.format.gateBytes,d=u+layer.format.gateBytes;
    require(layer.begin(8,remap,1),"Initial disposable bank");
    for(int id=0;id<8;++id) layer.save(id,1,g,u,d);
    auto base=layer.storage[0].address;
    layer.release();
    require(layer.begin(62,remap,2) && layer.capacity==62,"Grow to full width");
    require(layer.storage[0].address==base,"Growth replaced an existing bank");
    // If the OS purged the first eight between visits, fill them again.
    for(int id=0;id<62;++id) layer.save(id,2,g,u,d);
    std::fill(bytes.begin(),bytes.end(),0);
    require(layer.load(61,false,g,u,d) && bytes.front()==0x56 && bytes.back()==0x56,
            "Missing or corrupt entry in final partial bank");
    layer.release();
    discard(layer.storage[1]);
    require(layer.begin(62,remap,3),"Restore banks");
    require(!layer.load(9,false,g,u,d),"Purged slot remained a hit");
    if(layer.load(61,false,g,u,d)) require(bytes.front()==0x56 && bytes.back()==0x56,"Stale weights");
    layer.release();
    layer.trim(8);
    for(unsigned i=1;i<C::Spare::banks;++i) require(!layer.storage[i].address,"Shrink retained a tail bank");
    layer.trim(0);
    require(!layer.storage[0].address && !layer.capacity,"Pressure must release every bank");
}

static void budgetTest(Quant quant){
    constexpr uint64_t GiB=1ULL<<30;
    HotBudget hot;
    hot.quant=quant;
    const unsigned warning=quant==Quant::Q4?8:12, longWarning=quant==Quant::Q4?8:11;
    require(hot.choose(true,256,1,7*GiB,100)==16,"Normal hot budget");
    require(hot.choose(false,256,2,3*GiB,100)==warning,"Transient warning");
    require(hot.choose(false,256,1,7*GiB,100)==warning,"No immediate regrowth");
    require(hot.choose(false,256,2,3*GiB,101)==warning,"Small swap first batch");
    require(hot.choose(false,256,2,3*GiB,102)==warning,"Small swap second batch");
    const uint64_t pagesPerMiB=HotBudget::MiB/vm_page_size;
    auto swap=[&](unsigned MiB){return hot.choose(false,256,2,3*GiB,100+MiB*pagesPerMiB);};
    require(swap(8)==8,"Moderate swap traffic");
    require(swap(48)==4,"Heavy swap traffic");
    require(swap(192)==0,"Sustained swap traffic");
    for(int i=0;i<47;++i) require(swap(192)==0,"Wait for swap activity to subside");
    require(swap(192)==4,"First recovery step");
    for(int i=0;i<15;++i) require(swap(192)==4,"Wait before growing again");
    require(swap(192)==8,"Second recovery step");
    for(int i=0;i<32;++i) require(swap(192)==8,"Partial recovery limit");
    require(hot.choose(true,512,1,4*GiB,102)==warning,"Constrained start");
    require(hot.choose(false,513,2,4*GiB,102)==longWarning,"KV growth during warning");
    require(hot.choose(false,513,4,5*GiB,102)==0,"Critical pressure");
    for(int i=0;i<20;++i) require(hot.choose(false,513,1,5*GiB/2,102)==0,"Low recovery headroom");
    require(hot.choose(false,513,1,4*GiB,102)==0,"Need sustained headroom");
    require(hot.choose(true,1,1,GiB,102)==0,"Low headroom");
    require(hot.choose(true,8193,2,7*GiB,102)==8,"Context cap");
    require(hot.choose(false,16385,1,7*GiB,102)==4,"Long context cap");
    require(hot.choose(false,24577,1,7*GiB,102)==0,"Longest context cap");
    for(int i=0;i<64;++i) require(hot.choose(false,24577,1,7*GiB,102)==0,"Do not exceed context cap");
    require(hot.choose(true,512,1,7*GiB,0)==16,"Reset budget for new turn");
    require(hot.choose(false,512,1,7*GiB,UINT64_MAX)==0,"Large swap counter difference");
    const size_t step=ExpertFormat(quant).perExpert*ExpertCache::layers;
    Reclaimable region;
    require(region.acquire(step)==Reclaimable::Empty,"Initial allocation");
    region.release();
    discard(region);
    require(region.acquire(step)==Reclaimable::Empty,"Purged data must be invalidated");
    if(quant!=Quant::Q4){
        require(SpareBudget::choose(true,0,6*GiB,step)==24,"Spare cache maximum");
        require(SpareBudget::choose(true,0,3*GiB,step)==0,"Insufficient headroom");
        require(SpareBudget::choose(false,16,3200ULL<<20,step)==8,"Trim");
        require(SpareBudget::choose(false,16,2*GiB,step)==0,"Release");
        require(SpareBudget::choose(false,8,6*GiB,step)==8,"Do not regrow");
        return;
    }
    constexpr size_t base=3402ULL<<20;
    HotBudget vm;
    vm.quant=quant;
    vm.adaptive=true;
    require(vm.choose(true,128,1,8*GiB,100)==16,"Healthy start");
    require(vm.choose(false,128,2,4*GiB,100)==12,"Retain smaller Metal bank");
    require(vm.choose(false,128,2,4*GiB,101)==8,"Reduce on swap");
    require(vm.choose(false,128,2,8*GiB,101)==8,"No growth during warning");
    require(vm.choose(true,128,2,5*GiB,101)==8,"Limited headroom before load");
    require(vm.choose(true,128,2,7*GiB,101)==12,"Ample headroom before load");
    require(vm.choose(false,128,2,2600ULL<<20,101)==8,"Shrink under sustained pressure");
    SpareBudget policy;
    auto cycle=[&](int level,uint64_t available,uint64_t fixed=3402ULL<<20){
        vm.level=level;
        vm.headroom=available;
        const auto n=policy.choose(vm,fixed,step);
        require(!n || fixed+n*step<=SpareBudget::ceiling,"Total exceeds 8 GB");
        return n;
    };
    // Synthetic input only, never reserve several gigabytes to test thresholds.
    for(int i=0;i<8;i++) cycle(1,7*GiB);
    require(policy.slots==20 && base+20*step<=5000000000ULL,"Five GB target");
    for(int i=0;i<40;i++) cycle(1,7*GiB);
    require(policy.slots==62 && base+63*step>8000000000ULL,"Eight GB ceiling");
    require(cycle(1,7*GiB,base+6*step)==56,"Growing context displaces cached weights");
    require(!cycle(2,7*GiB),"Warning releases the discardable cache");
    require(cycle(4,7*GiB)==0,"Critical pressure");
    for(int i=0;i<8;i++) require(cycle(1,7*GiB)==0,"Cooldown");
    require(cycle(1,7*GiB)>0,"Recover after sustained headroom");
    vm.swapped=true;
    require(!cycle(1,7*GiB),"New swap traffic");
    vm.swapped=false;
    for(int i=0;i<12;i++) cycle(1,7*GiB);
    require(policy.slots>0 && !cycle(0,7*GiB),"Unknown telemetry");
    for(int i=0;i<12;i++) cycle(1,7*GiB);
    require(policy.slots>0 && !cycle(1,2*GiB),"Low headroom");
    for(int i=0;i<80;i++) require(!cycle(1,10*GiB,9*GiB),"Budget underflow");
    for(int i=0;i<80;i++) cycle(1,3800ULL<<20);
    require(policy.slots==20,"Insufficient excess for expansion");
    policy.observe(40,25);
    for(int i=0;i<65;i++) require(!cycle(2,7*GiB),"Repeated purges caused cache churn");
    for(int i=0;i<16;i++) require(!cycle(1,7*GiB),"Wait for recovery after purges");
    require(cycle(1,7*GiB)>0,"Regrow after purges");
    vm.debt=8*HotBudget::MiB;
    require(cycle(1,7*GiB)==0,"Swap debt");
    std::cout<<"Synthetic memory tests passed for 5 GB, 8 GB, KV growth, shrink and recovery.\n";
}

static void checkGather(Device &gpu,unsigned quota,Quant quant=defaultQuant) {
    using C=ExpertCache;
    C cache(gpu,quota,quant);
    const bool q4=quant==Quant::Q4,iq2=quant==Quant::IQ2;
    require(cache.quant==quant && cache.spare[0].format.quant==quant,"Mixed expert formats");
    require(cache.gateBytes==4096*(q4?144u:iq2?74u:98u) &&
            cache.downBytes==4096*(q4?144u:iq2?98u:110u),"Wrong expert strides");
    require(gpu.pipeline.count(cache.gateKernel) && gpu.pipeline.count(cache.downKernel),"Missing Metal kernels");
    const size_t gates=iq2?C::layers*cache.gateBytes+8*DraftExperts::q8Bytes:C::uniqueMax*cache.gateBytes;
    require(cache.gates.length==gates && cache.ups.length==gates &&
            cache.downs.length==C::uniqueMax*cache.downBytes,"Unexpected scratch allocation");
    auto checkBanks=[&](unsigned keep){
        require(cache.quota==keep,"Incorrect retained quota");
        for(unsigned b=0;b<C::baseBanks;++b){
            if(keep<C::limits[b+1]){
                require(cache.page[b]==nil,"Inactive bank still attached");
                continue;
            }
            const unsigned width=C::limits[b+1]-C::limits[b];
            require(cache.page[b].length==width*C::layers*cache.perExpert,"Incorrect bank size");
            for(unsigned layer:{0u,17u,C::layers-1}){
                auto view=cache.retained(layer,b);
                require(view.buf==cache.page[b] && view.offset==layer*width*cache.perExpert,"Incorrect bank view");
                for(unsigned j=0;j<width;++j) for(unsigned part=0;part<3;++part)
                    require(cache.slice(layer,part,C::uniqueMax+C::limits[b]+j)==
                            view.data<unsigned char>()+j*cache.perExpert+part*cache.gateBytes,"Incorrect expert slice");
            }
        }
        for(unsigned eb=0;eb<C::extBanks;++eb){
            if(keep<C::limits[C::baseBanks+eb+1]){
                for(unsigned l=0;l<C::layers;++l)
                    require(cache.vpage[l][eb]==nil,"Inactive volatile bank still attached");
            }
        }
    };
    auto resize=[&](unsigned keep){
        // Hold references to dropped objects to check their backing is
        // released immediately, including when Metal retains a reference.
        id<MTLBuffer> previous[C::baseBanks]={};
        for(unsigned b=0;b<C::baseBanks;++b) previous[b]=cache.page[b];
        cache.resize(gpu,keep);
        checkBanks(keep);
        for(unsigned b=0;b<C::baseBanks;++b) if(previous[b]){
            if(keep>=C::limits[b+1])
                require(previous[b]==cache.page[b],"Surviving bank was replaced");
            else
                require([previous[b] setPurgeableState:MTLPurgeableStateKeepCurrent]==MTLPurgeableStateEmpty,
                        "Dropped bank backing still resident");
        }
    };
    checkBanks(quota);
    // An artificially small second cache forces frequent eviction.
    if(quota) cache.budget.slots=6;
    DraftExperts mtp;
    Mapping core,head,tail;
    if(q4){
        core.openFile(part2Info.path,part2Info.size);
        tail.openFile(part3Info.path,part3Info.size);
        madvise(tail.base,tail.size,MADV_RANDOM);
    }else if(iq2) core.openFile(iq2Info.path,iq2Info.size);
    else core.openFile(iq3Info.path,iq3Info.size);
    require((cache.packed.file>=0)==(q4 && !getenv("QWEN_Q4_UNPACKED") &&
            access("build-native/q4/experts.q4k",F_OK)==0),"Unexpected packed mode");
    head.openFile(mtpInfo.path,mtpInfo.size);
    madvise(core.base,core.size,MADV_RANDOM);
    madvise(head.base,head.size,MADV_RANDOM);
    auto ids=gpu.alloc(C::uniqueMax);
    auto indices=ids.data<unsigned>();
    auto verify=[](Mapping &file,size_t disk,const void *data,size_t bytes){
        require(!memcmp(static_cast<const char *>(file.base)+disk,data,bytes),"Expert bytes differ");
    };
    unsigned original[C::uniqueMax];
    auto checkSlot=[&](unsigned layer,unsigned part,unsigned slot,unsigned expert) {
        size_t bytes=part==2?cache.downBytes:cache.gateBytes;
        require(slot<C::uniqueMax+cache.quota && expert<256,"Slot or expert out of range");
        Mapping &shard=q4 && (layer>36 || (layer==36 && part!=2)) ? tail : core;
        verify(shard,cache.disk[layer][part]+expert*bytes,cache.slice(layer,part,slot),bytes);
    };
    auto gather=[&](unsigned layer,unsigned n) {
        std::copy_n(original,8*n,indices);
        auto check=[&](unsigned part){
            for(unsigned j=0;j<n*8;++j) checkSlot(layer,part,indices[j],original[j]);
        };
        cache.gather(gpu,layer,ids,n,[&]{
            check(0);
            check(1);
        });
        check(2);
        gpu.finish();
    };
    auto pass=[&](unsigned layer,unsigned n,unsigned first,unsigned stride) {
        for(unsigned i=0;i<8*n;++i) original[i]=(first+i%8+stride*(i/8))%256;
        gather(layer,n);
    };
    pass(0,3,0,8);
    pass(39,3,8,5);
    pass(36,2,245,8);
    constexpr auto q=DraftExperts::q8Bytes;
    auto draft=[&](unsigned start,bool reverse) {
        for(unsigned j=0;j<8;++j) original[j]=indices[j]=start+(reverse?7-j:j);
        auto before=mtp.misses;
        auto down=mtp.gather(gpu,cache,ids,[&](Buffer g,Buffer u){
            for(unsigned j=0;j<8;++j){
                require(indices[j]<8,"Draft slot out of range");
                verify(head,mtp.disk[0]+q*original[j],g.data<char>()+indices[j]*q,q);
                verify(head,mtp.disk[1]+q*original[j],u.data<char>()+indices[j]*q,q);
            }
        });
        for(unsigned j=0;j<8;++j) verify(head,mtp.disk[2]+q*original[j],down.data<char>()+indices[j]*q,q);
        gpu.finish();
        return mtp.misses-before;
    };
    // A cold draft writes all eight Q8 slots. Verify the final loan by
    // comparing its bytes directly, including the two narrow IQ2 matrices.
    const int lastLoan=cache.hot[C::layers-1][quota].id;
    require(lastLoan>=0,"Missing last-layer loan");
    require(draft(211,false)==8,"Cold draft");
    for(unsigned part=0;part<3;++part) checkSlot(C::layers-1,part,C::layers-1,lastLoan);
    require(draft(211,true)==0,"Reordered draft");
    require(draft(214,false)==3,"Partial draft");
    pass(0,3,0,8);
    // Count actual overlaps with the draft region in each staging buffer.
    auto expectedReloads=[&](){
        size_t lost=0;
        for(unsigned j=1;j<=8;++j){
            if(cache.gates.length-j*q<cache.scratchUsed*cache.gateBytes ||
               cache.ups.length-j*q<cache.scratchUsed*cache.gateBytes ||
               cache.downs.length-j*q<cache.scratchUsed*cache.downBytes) ++lost;
        }
        return lost;
    };
    size_t expected=expectedReloads();
    require(draft(214,true)==expected,"Incorrect draft reload after target batch");
    pass(0,1,0,8);
    require(draft(214,false)<8,"Short batch failed to retain draft slots");
    if(quota) discard(cache.spare[0].storage[0]);
    pass(0,3,0,8);
    pass(0,8,80,8);
    pass(39,8,0,3);
    expected=expectedReloads();
    require(draft(214,false)==expected,"Incorrect draft reload after full batch");
    pass(0,2,8,4);
    pass(39,1,3,0);
    // Read errors and exceptions from the gate callback must join the workers.
    auto reject=[&](int fd,bool failGate){
        C::Work io(fd,1);
        auto make=[&](id<MTLBuffer> b,unsigned k){return C::Read{
            static_cast<unsigned char *>(b.contents),cache.gateBytes,cache.disk[0][k]};};
        io.add(0,make(cache.gates,0),make(cache.ups,1),make(cache.downs,2));
        try {
            io.run(gpu,[&]{if(failGate) throw runtime_error("test gate");});
        } catch(const runtime_error &e){
            if(failGate) gpu.finish();
            require(failGate?string(e.what())=="test gate":string(e.what()).find("Expert read failed")==0,
                    "Unexpected failure");
            return;
        }
        throw runtime_error("Expected worker error");
    };
    reject(-1,false);
    reject(cache.fd,true);

    if(quota==16){
        resize(12);
        resize(16);
    }
    if(quota!=12) return;
    // Fill a previously untouched layer. Its borrowed expert sits at scratch
    // index layer, outside both the retained page and the draft region.
    constexpr unsigned layer=17;
    pass(layer,2,0,8);
    draft(180,false);
    auto &row=cache.hot[layer];
    const int loan=row[quota].id;
    require(loan>=0,"Missing borrowed expert");
    unsigned fresh=128;
    for(unsigned keep:{11,8,4,0,4,8}){
        unsigned old=cache.quota,survivors=std::min(old,keep);
        // Rank the last slot highest so a prefix-only resize cannot pass.
        std::array<bool,256> expected{};
        for(unsigned j=0;j<old;++j){
            require(row[j].id>=0 && row[j].id<256,"Unfilled retained page");
            cache.recent[layer][row[j].id]=1000+j;
            if(j>=old-survivors) expected[row[j].id]=true;
        }
        auto draftIDs=cache.draftIDs;
        auto scratchUsed=cache.scratchUsed;
        auto before=cache.misses;
        resize(keep);
        require(cache.quota==keep && !cache.budget.slots && !cache.spare[layer].storage[0].address,
                "Resize did not reset spare cache");
        require(cache.draftIDs==draftIDs && cache.scratchUsed==scratchUsed && cache.misses==before,
                "Resize invalidated scratch or changed load counts");
        require(row[keep].id==loan,"Lost borrowed slot");
        for(unsigned part=0;part<3;++part) checkSlot(layer,part,layer,loan);
        if(old==12) require(draft(180,true)==0,"Resize forced draft reloads");
        unsigned hits=1;
        original[0]=loan;
        for(unsigned j=0;j<keep;++j){
            int id=row[j].id;
            if(id<0) continue;
            require(id<256 && expected[id],"Resize retained the wrong expert");
            expected[id]=false;
            for(unsigned part=0;part<3;++part) checkSlot(layer,part,C::uniqueMax+j,id);
            if(hits<8) original[hits++]=id;
        }
        require(std::none_of(expected.begin(),expected.end(),[](bool b){return b;}),"Lost a high-scoring expert");
        for(unsigned j=hits;j<8;++j) original[j]=fresh++;
        gather(layer,1);
        require(cache.misses-before==8-hits,"Resize caused avoidable expert reads");
    }
}

int main() {
    @autoreleasepool {
        try {
            budgetTest(Quant::Q4);
            budgetTest(Quant::IQ3);
            budgetTest(Quant::IQ2);
            checkSpareBanks();
            Device gpu;
            for(unsigned quota:{0,4,8,11,12,16}) @autoreleasepool {checkGather(gpu,quota);}
            // A single process can load alternate checkpoints with the same Metal device.
            if(hasIQ3Layout && hasQ4Layout)
                checkGather(gpu,12,defaultQuant==Quant::Q4?Quant::IQ3:Quant::Q4);
            if(hasIQ2Layout) for(unsigned quota:{0,12,16}) @autoreleasepool {
                checkGather(gpu,quota,Quant::IQ2);
            }
            std::cout<<"Passed expert staging, forced eviction, scratch reuse and error handling.\n";
            return 0;
        } catch(const std::exception &e){
            std::cerr<<e.what()<<"\n";
            return 1;
        }
    }
}
