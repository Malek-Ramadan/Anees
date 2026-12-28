#pragma once
#include "runtime.h"
#include <atomic>
#include <cerrno>
#include <memory>
#include <sys/uio.h>
#include "reclaim.h"

namespace q4 {

// Each routed matrix has 4096 blocks. Keep their strides, GGML type IDs
// and paged kernels together so all three agree for a given checkpoint.
struct ExpertLayout {
    size_t gateBytes,downBytes;
    unsigned gateType,downType;
    const char *gateKernel,*downKernel;
    static constexpr ExpertLayout forQuant(Quant q){
        switch(q){
            case Quant::IQ2: return {4096*74,4096*98,17,18,"moe_gate_up_iq2_v2","moe_down_iq2_v2"};
            case Quant::IQ3: return {4096*98,4096*110,18,21,"moe_gate_up_v2","moe_down_v2"};
            case Quant::Q4: return {4096*144,4096*144,12,12,"moe_gate_up_q4_v2","moe_down_q4_v2"};
        }
        throw runtime_error("Unknown expert format");
    }
};
struct ExpertFormat : ExpertLayout {
    Quant quant;
    size_t perExpert;
    static constexpr unsigned q4Width=8;
    unsigned width;
    constexpr explicit ExpertFormat(Quant q):ExpertLayout(forQuant(q)),quant(q),
        perExpert(2*gateBytes+downBytes),width(q==Quant::Q4?q4Width:SpareBudget::iqSlots){}
};

// The compact buffer has the same row layout as the source. Only the router's
// integer IDs are remapped. It is never necessary to round or re-quantize a byte.
struct ExpertCache : ExpertFormat {
    static constexpr unsigned layers=40, routes=8, uniqueMax=routes*MaxBatch;
    static constexpr size_t q8Bytes=2048*512/32*34;
    // The first 40 slots may hold loans across drafts. IQ2_XS gate/up
    // blocks leave too little room for eight Q8 matrices in slots 40..63.
    static constexpr size_t scratchBytes(size_t stride){
        return std::max(uniqueMax*stride,layers*stride+routes*q8Bytes);
    }
    static constexpr unsigned maxHot=HotBudget::maxAdaptive;
    struct Slot { int id=-1; unsigned last=0; };
    struct Read { unsigned char *out; size_t len,offset; int source=-1; };
    // Optional, page-aligned copy made by pack-q4.py. One vectored read
    // scatters an expert straight into the existing Metal buffers.
    struct Packed {
        static constexpr size_t header=16384, entryBytes=ExpertFormat(Quant::Q4).perExpert;
        int file=-1;
        explicit Packed(Quant q){
            if(q!=Quant::Q4 || getenv("QWEN_Q4_UNPACKED")) return;
            int f=open("build-native/q4/experts.q4k",O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK);
            if(f<0) return;
            static constexpr char tag[]="Qwen4-35B-A3B-Q4_K_M/40x256/guD/v1\n"
                "c89ad6bea5473ac7b2d52af431c02303f5b2b96cff285e14f920876277f346fd";
            char buf[sizeof(tag)-1];
            struct stat st;
            if(fstat(f,&st) || !S_ISREG(st.st_mode) || size_t(st.st_size)!=header+layers*256*entryBytes ||
               pread(f,buf,sizeof(buf),0)!=sizeof(buf) || memcmp(buf,tag,sizeof(buf)) ||
               fcntl(f,F_NOCACHE,1)<0 || fcntl(f,F_RDAHEAD,0)<0) {
                close(f);
                return;
            }
            file=f;
        }
        ~Packed(){if(file>=0) close(file);}
        struct Job {off_t offset; iovec pieces[3];};
        struct Batch {
            int file;
            Job jobs[uniqueMax];
            unsigned count;
            std::atomic<unsigned> next{0};
            std::atomic<int> error{0};
            static void fetch(void *opaque,size_t){
                auto &batch=*static_cast<Batch *>(opaque);
                while(!batch.error.load(std::memory_order_relaxed)){
                    unsigned j=batch.next.fetch_add(1,std::memory_order_relaxed);
                    if(j>=batch.count) return;
                    auto &job=batch.jobs[j];
                    ssize_t n;
                    do {n=preadv(batch.file,job.pieces,3,job.offset);} while(n<0 && errno==EINTR);
                    // Never publish a short or partially filled expert to Metal.
                    if(n!=ssize_t(entryBytes)) batch.error.store(n<0?errno:EIO);
                }
            }
            void read(){
                if(!count) return;
                dispatch_apply_f(std::min(16u,count),dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),this,fetch);
                if(error) throw runtime_error(string("Packed expert read failed: ")+strerror(error));
            }
        };
    } packed;
    // All gate and up reads are scheduled first. Once these are complete
    // the GPU can use them while the last reads land in a separate buffer.
    struct Work {
        const int fd;
        const unsigned count;
        Read reads[3*uniqueMax];
        std::atomic<unsigned> next{0}, gatesLeft{0};
        dispatch_semaphore_t ready;
        std::atomic<int> error{0};
        Work(int file,unsigned experts):fd(file),count(3*experts),gatesLeft(2*experts){}
        void add(unsigned i, Read gate, Read up, Read down){
            reads[2*i]=gate;
            reads[2*i+1]=up;
            reads[2*count/3+i]=down;
        }
        static void fetch(void *opaque, size_t) {
            auto &w=*static_cast<Work *>(opaque);
            while(!w.error.load(std::memory_order_relaxed)){
                unsigned i=w.next.fetch_add(1,std::memory_order_relaxed);
                if(i>=w.count) return;
                auto r=w.reads[i];
                while(r.len) {
                    ssize_t n=pread(r.source<0?w.fd:r.source,r.out,r.len,r.offset);
                    if(n<0 && errno==EINTR) continue;
                    if(n<=0) {
                        w.error.store(n<0?errno:EIO);
                        dispatch_semaphore_signal(w.ready);
                        return;
                    }
                    r.out+=n; r.offset+=n; r.len-=n;
                }
                if(i<w.count/3*2 && w.gatesLeft.fetch_sub(1)==1)
                    dispatch_semaphore_signal(w.ready);
            }
        }
        template<class EncodeHits,class EncodeGate>
        void runOverlapped(Device &gpu,EncodeHits hits,EncodeGate gate) {
            if(!count){
                gpu.start();
                hits();
                return;
            }
            ready=dispatch_semaphore_create(0);
            auto q=dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0);
            auto group=dispatch_group_create();
            Work *w=this;
            dispatch_group_async(group,q,^{
                dispatch_apply_f(std::min(16u,w->count),q,w,Work::fetch);
            });
            try {
                // Execute shared and cache-hit experts on Metal while SSD reads run.
                gpu.start();
                hits();
                gpu.commit();
            } catch(...) {
                dispatch_group_wait(group,DISPATCH_TIME_FOREVER);
                gpu.drain();
                throw;
            }
            dispatch_semaphore_wait(ready,DISPATCH_TIME_FOREVER);
            try {
                if(!error){
                    // Commit missed gate/up asynchronously so Metal runs them while down reads finish.
                    gpu.start();
                    gate();
                    gpu.commit();
                }
            } catch(...) {
                // Workers borrow this stack frame and the Metal buffers.
                dispatch_group_wait(group,DISPATCH_TIME_FOREVER);
                gpu.drain();
                throw;
            }
            dispatch_group_wait(group,DISPATCH_TIME_FOREVER);
            if(error) {
                gpu.drain();
                throw runtime_error(string("Expert read failed: ")+strerror(error));
            }
            gpu.start();
        }
        template<class EncodeGate>
        void run(Device &gpu,EncodeGate gate) {
            if(!count){
                gpu.start();
                gate();
                return;
            }
            ready=dispatch_semaphore_create(0);
            auto q=dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0);
            auto group=dispatch_group_create();
            Work *w=this;
            dispatch_group_async(group,q,^{
                dispatch_apply_f(std::min(16u,w->count),q,w,Work::fetch);
            });
            dispatch_semaphore_wait(ready,DISPATCH_TIME_FOREVER);
            try {
                if(!error){
                    gpu.start();
                    gate();
                    gpu.commit();
                }
            } catch(...) {
                // Workers borrow this stack frame and the Metal buffers.
                dispatch_group_wait(group,DISPATCH_TIME_FOREVER);
                gpu.drain();
                throw;
            }
            dispatch_group_wait(group,DISPATCH_TIME_FOREVER);
            if(error) {
                gpu.drain();
                throw runtime_error(string("Expert read failed: ")+strerror(error));
            }
            gpu.start();
        }
    };

    // Evicted and bypassed experts can get a second chance in discardable
    // CPU memory. Pin all requested entries for the duration of one gather.
    struct Spare {
        ExpertFormat format{defaultQuant};
        static constexpr unsigned banks=(SpareBudget::maxSlots+q4Width-1)/q4Width;
        Reclaimable storage[banks];
        Slot saved[SpareBudget::maxSlots];
        unsigned capacity=0;
        unsigned revisited=0,lost=0;
        // Retain full banks when changing size. Clear a partial bank if
        // the new limit would otherwise leave it over budget.
        void trim(unsigned slots){
            for(unsigned i=0;i<banks;++i){
                size_t allowed=slots>i*format.width?(slots-i*format.width)*format.perExpert:0;
                if(storage[i].bytes>allowed) storage[i].clear();
            }
            capacity=std::min(capacity,slots);
        }
        void release(){
            for(unsigned j=0;j<capacity;j+=format.width) storage[j/format.width].release();
        }
        bool begin(unsigned slots,const int *remap,unsigned step){
            if(!slots) return false;
            const auto width=format.width;
            capacity=0;
            for(unsigned j=0;j<slots;j+=width){
                const unsigned n=std::min(width,slots-j);
                auto &bank=storage[j/width];
                bool existing=bank.bytes==n*format.perExpert;
                auto state=bank.acquire(n*format.perExpert);
                if(existing){
                    ++revisited;
                    if(state!=Reclaimable::Retained) ++lost;
                }
                if(state==Reclaimable::Unavailable) break;
                if(state==Reclaimable::Empty) std::fill_n(saved+j,n,Slot{});
                capacity+=n;
            }
            for(unsigned j=0;j<capacity;++j)
                if(saved[j].id>=0 && remap[saved[j].id]==-2) saved[j].last=step;
            return capacity!=0;
        }
        unsigned char *entry(unsigned i){
            return reinterpret_cast<unsigned char *>(storage[i/format.width].address)+(i%format.width)*format.perExpert;
        }
        void save(int id,unsigned step,const unsigned char *g,const unsigned char *u,const unsigned char *d){
            unsigned v=capacity;
            for(unsigned j=0;j<capacity;++j){
                if(saved[j].id==id) return;
                if(saved[j].last==step) continue;
                if(v==capacity || saved[j].last<saved[v].last) v=j;
            }
            if(v==capacity) return;
            saved[v]={id,step};
            auto *p=entry(v);
            memcpy(p,g,format.gateBytes);
            memcpy(p+format.gateBytes,u,format.gateBytes);
            memcpy(p+2*format.gateBytes,d,format.downBytes);
        }
        bool load(int id,bool promote,unsigned char *g,unsigned char *u,unsigned char *d){
            for(unsigned i=0;i<capacity;++i) if(saved[i].id==id){
                auto *p=entry(i);
                memcpy(g,p,format.gateBytes);
                memcpy(u,p+format.gateBytes,format.gateBytes);
                memcpy(d,p+2*format.gateBytes,format.downBytes);
                if(promote) saved[i]=Slot{};
                return true;
            }
            return false;
        }
    } spare[layers];
    SpareBudget budget;
    unsigned peakSpareMiB=0;
    const size_t slotBytes=perExpert*layers;
    size_t peakBudgetBytes=0,spareHits=0;
    unsigned expansions=0,contractions=0,discarded=0,recentPurges=0;
    void rebalance(const HotBudget &vm,size_t fixed){
        if(quant!=Quant::Q4 || quota>HotBudget::full) return;
        unsigned revisited=0,lost=0;
        for(auto &s:spare){
            revisited+=s.revisited;
            lost+=s.lost;
            s.revisited=s.lost=0;
        }
        discarded+=lost;
        budget.observe(revisited,lost);
        const unsigned previous=budget.slots;
        const unsigned next=budget.choose(vm,fixed,slotBytes);
        if(next<previous){
            ++contractions;
            for(auto &s:spare) s.trim(next);
        }
        if(next>previous) ++expansions;
        peakSpareMiB=std::max(peakSpareMiB,unsigned((next*slotBytes+1048575)/1048576));
    }
    void rebalance(bool first){
        if(quant==Quant::Q4 || quota!=HotBudget::full) return;
        const unsigned previous=budget.slots;
        budget.update(first,perExpert*layers);
        if(budget.slots<previous) for(auto &s:spare) s.trim(0);
        peakSpareMiB=std::max(peakSpareMiB,unsigned((budget.slots*layers*perExpert+1048575)/1048576));
    }
    int fd=-1,tail=-1;
    int source[layers][3]={};
    size_t disk[layers][3]={};
    Slot hot[layers][maxHot+1];
    std::array<std::array<uint16_t,256>,layers> recent{};
    unsigned quota=0,step=0;
    size_t misses=0,carried=0;
    unsigned resizes=0;
    // Between proposals a short target batch may only touch the beginning
    // of scratch. Its high-water mark covers all layers and intervening passes.
    // Shared scratch stays at fixed addresses across changes to the retained quota.
    static constexpr unsigned invalid=256;
    std::array<unsigned,routes> draftIDs;
    unsigned scratchUsed=0;
    id<MTLBuffer> gates,ups,downs;
    // Independently releasable banks follow the budget steps. Banks 0..4 (up to
    // 16 slots/layer) are shared non-volatile Metal buffers; banks 5..9 (slots
    // 16..79) are per-layer volatile Metal buffers pinned non-volatile only for
    // the single layer currently executing on GPU so macOS can reclaim them
    // without swapping.
    static constexpr unsigned baseBanks=5, extBanks=5, banks=baseBanks+extBanks;
    static constexpr unsigned limits[banks+1]={0,4,8,11,12,16,32,48,64,96,128};
    static_assert(limits[banks]==maxHot && uniqueMax==64);
    id<MTLBuffer> page[baseBanks]={};
    id<MTLBuffer> vpage[layers][extBanks]={};
    bool layerVolatile[layers]={};
    size_t layerBytes(unsigned b) const {return (limits[b+1]-limits[b])*perExpert;}
    size_t volatileBytes() const {
        size_t bytes=0;
        for(unsigned l=0;l<layers;++l) if(layerVolatile[l])
            for(unsigned eb=0;eb<extBanks;++eb)
                if(vpage[l][eb]) bytes+=vpage[l][eb].length;
        return bytes;
    }
    size_t retainedBytes() const {
        size_t bytes=0;
        for(unsigned l=0;l<layers;++l)
            for(unsigned eb=0;eb<extBanks;++eb)
                if(vpage[l][eb]) bytes+=vpage[l][eb].length;
        for(unsigned b=0;b<baseBanks;++b) if(page[b]) bytes+=page[b].length;
        return bytes;
    }
    size_t unallocatedExtendedBytes() const {
        size_t target=size_t(quota)*slotBytes;
        size_t cur=retainedBytes();
        return target>cur?target-cur:0;
    }
    void releaseVolatileLayer(){
        // Extended banks stay non-volatile during active turns so macOS does
        // not purge hot experts mid-reply; parkVolatile() marks them volatile
        // when idle and trim() shrinks them immediately under memory pressure.
    }
    void parkVolatile(){
        for(unsigned l=0;l<layers;++l){
            bool any=false;
            for(unsigned eb=0;eb<extBanks;++eb) if(vpage[l][eb]){
                [vpage[l][eb] setPurgeableState:MTLPurgeableStateVolatile];
                any=true;
            }
            if(any) layerVolatile[l]=true;
        }
    }
    void acquireVolatileLayer(Device &gpu,unsigned layer){
        for(unsigned eb=0;eb<extBanks;++eb){
            const unsigned b=baseBanks+eb;
            if(limits[b]>=quota) break;
            __strong id<MTLBuffer> &buf=vpage[layer][eb];
            bool reset=false;
            if(!buf){
                buf=[gpu.dev newBufferWithLength:layerBytes(b) options:MTLResourceStorageModeShared];
                reset=true;
            } else if(layerVolatile[layer]) {
                auto prev=[buf setPurgeableState:MTLPurgeableStateNonVolatile];
                if(prev!=MTLPurgeableStateVolatile && prev!=MTLPurgeableStateNonVolatile){
                    ++discarded;
                    ++recentPurges;
                    reset=true;
                }
            }
            if(reset){
                for(unsigned s=limits[b];s<limits[b+1];++s) hot[layer][s]=Slot{};
            }
        }
        layerVolatile[layer]=false;
    }
    Buffer retained(unsigned layer,unsigned b) const {
        // Bind scratch as a placeholder for an inactive bank.
        if(b<baseBanks) return page[b]?Buffer{page[b],layer*layerBytes(b)}:Buffer{gates};
        id<MTLBuffer> vb=vpage[layer][b-baseBanks];
        return vb?Buffer{vb,0}:Buffer{gates};
    }
    static constexpr unsigned bankOfSlot(unsigned id){
        return id<4?0:id<8?1:id<11?2:id<12?3:id<16?4:id<32?5:id<48?6:id<64?7:id<96?8:9;
    }
    unsigned char *slice(unsigned layer,unsigned part,unsigned slot) const {
        if(slot<uniqueMax){
            auto buf=part==0?gates:part==1?ups:downs;
            return (unsigned char *)buf.contents+slot*(part==2?downBytes:gateBytes);
        }
        unsigned id=slot-uniqueMax;
        unsigned b=bankOfSlot(id);
        return retained(layer,b).data<unsigned char>()+(id-limits[b])*perExpert+part*gateBytes;
    }
    void resize(Device &gpu,unsigned keep){
        releaseVolatileLayer();
        if(keep==quota) return;
        if(std::find(limits,limits+banks+1,keep)==limits+banks+1)
            throw runtime_error("Unsupported expert cache size");
        if(step) ++resizes;
        if(quant==Quant::Q4){
            if(budget.slots) ++contractions;
            budget.slots=0;
            budget.stable=0;
        } else budget={};
        for(auto &sp:spare) sp.trim(0);
        // Install base non-volatile banks eagerly; extended banks allocate lazily
        // per layer as volatile Metal buffers.
        for(unsigned b=0;b<baseBanks && limits[b]<keep;++b) if(!page[b]){
            page[b]=[gpu.dev newBufferWithLength:layers*layerBytes(b) options:MTLResourceStorageModeShared];
            if(!page[b]){keep=limits[b];break;}
        }
        for(unsigned l=0;l<layers;++l){
            auto &row=hot[l];
            Slot borrowed=row[quota];
            row[quota]=Slot{};
            auto better=[&](const Slot &x,const Slot &y){
                if(x.id<0 || y.id<0) return x.id>y.id;
                auto a=recent[l][x.id],b=recent[l][y.id];
                return a!=b?a>b:x.last>y.last;
            };
            if(keep && keep<quota){
                // Pin any retiring volatile bank that still has live entries.
                bool pinned[extBanks]={};
                for(unsigned eb=0;eb<extBanks;++eb){
                    unsigned b=baseBanks+eb;
                    if(limits[b]>=keep && limits[b]<quota && vpage[l][eb]){
                        if(!layerVolatile[l]) { pinned[eb]=true; }
                        else {
                            auto prev=[vpage[l][eb] setPurgeableState:MTLPurgeableStateNonVolatile];
                            if(prev==MTLPurgeableStateVolatile || prev==MTLPurgeableStateNonVolatile) pinned[eb]=true;
                            else for(unsigned s=limits[b];s<limits[b+1];++s) row[s]=Slot{};
                        }
                    }
                }
                for(unsigned j=keep;j<quota;++j){
                    if(row[j].id<0) continue;
                    if(j>=HotBudget::full){
                        unsigned b=bankOfSlot(j);
                        if(!vpage[l][b-baseBanks] || !pinned[b-baseBanks]) continue;
                    }
                    auto victim=std::max_element(row,row+std::min(keep,HotBudget::full),better);
                    if(better(row[j],*victim)){
                        memcpy(slice(l,0,uniqueMax+unsigned(victim-row)),slice(l,0,uniqueMax+j),perExpert);
                        *victim=row[j];
                    }
                }
            }
            for(unsigned j=0;j<std::min(quota,keep);++j) carried+=row[j].id>=0;
            std::fill(row+std::min(quota,keep),row+maxHot+1,Slot{});
            row[keep]=borrowed;
        }
        for(unsigned b=0;b<baseBanks;++b) if(limits[b]>=keep && page[b]){
            [page[b] setPurgeableState:MTLPurgeableStateEmpty];
            page[b]=nil;
        }
        for(unsigned eb=0;eb<extBanks;++eb) if(limits[baseBanks+eb]>=keep){
            for(unsigned l=0;l<layers;++l) if(vpage[l][eb]){
                [vpage[l][eb] setPurgeableState:MTLPurgeableStateEmpty];
                vpage[l][eb]=nil;
            }
        }
        quota=keep;
    }
    static int openExperts(const FileInfo &info){
        int file=open(info.path,O_RDONLY|O_CLOEXEC);
        if(file<0) throw runtime_error(string("Could not open ")+info.path);
        if(fcntl(file,F_NOCACHE,1)<0 || fcntl(file,F_RDAHEAD,0)<0) {
            close(file);
            throw runtime_error("Cannot configure uncached expert reads");
        }
        return file;
    }
    template<size_t N>
    void indexExperts(const TensorInfo (&tensors)[N],int file,size_t fileBytes){
        for(const auto &t:tensors) {
            if(!strstr(t.key,"_exps.weight")) continue;
            int layer=std::stoi(t.key+4);
            int part=strstr(t.key,"gate_")?0:strstr(t.key,"up_")?1:2;
            unsigned expected=part==2?downType:gateType;
            if(layer<0 || layer>=40 || t.type!=expected || disk[layer][part] ||
               t.width!=(part==2?512u:2048u) || t.rows!=(part==2?2048u:512u) ||
               t.offset>fileBytes-256*(part==2?downBytes:gateBytes))
                throw runtime_error("Incompatible expert layout");
            disk[layer][part]=t.offset;
            source[layer][part]=file;
        }
    }
    explicit ExpertCache(Device &gpu,unsigned keep,Quant q=defaultQuant):ExpertFormat(q),packed(q) {
        for(auto &s:spare) s.format=*this;
        draftIDs.fill(invalid);
        if(keep>maxHot) throw runtime_error("Expert cache too large");
        gates=[gpu.dev newBufferWithLength:scratchBytes(gateBytes) options:MTLResourceStorageModeShared];
        ups=[gpu.dev newBufferWithLength:scratchBytes(gateBytes) options:MTLResourceStorageModeShared];
        downs=[gpu.dev newBufferWithLength:scratchBytes(downBytes) options:MTLResourceStorageModeShared];
        if(!gates || !ups || !downs) throw ResourcePause("Insufficient memory for expert staging. Try this message again later.");
        resize(gpu,keep);
        try {
            if(quant==Quant::Q4){
                // Layer 36 has gate and up in shard 3, but down in shard 2.
                fd=openExperts(part2Info);
                tail=openExperts(part3Info);
                indexExperts(part2Tensors,fd,part2Info.size);
                indexExperts(part3Tensors,tail,part3Info.size);
            }else if(quant==Quant::IQ2){
                fd=openExperts(iq2Info);
                indexExperts(iq2Tensors,fd,iq2Info.size);
            }else{
                fd=openExperts(iq3Info);
                indexExperts(iq3Tensors,fd,iq3Info.size);
            }
            for(auto &row:disk) for(auto offset:row) if(!offset) throw runtime_error("Missing expert tensor");
        } catch(...) {
            closeExperts();
            throw;
        }
    }
    void closeExperts(){if(fd>=0) close(fd); if(tail>=0) close(tail);}
    ~ExpertCache(){closeExperts();}
    ExpertCache(const ExpertCache &)=delete;

    template<class GateFn,class DownFn>
    void gatherOverlapped(Device &gpu,unsigned layer, Buffer ids, unsigned n,GateFn gateFn,DownFn downFn){
        acquireVolatileLayer(gpu,layer);
        auto *indices=ids.data<unsigned>();
        int remap[256];
        std::fill_n(remap,256,-1);
        Slot *row=hot[layer];
        ++step;
        const bool borrow=routes*n+layers<=uniqueMax;
        if(!borrow && !layer) for(auto &r:hot) r[quota]=Slot{};
        // Cap effective slots at the banks that successfully allocated for this layer.
        unsigned activeQuota=std::min(quota,HotBudget::full);
        for(unsigned eb=0;eb<extBanks;++eb){
            const unsigned b=baseBanks+eb;
            if(limits[b]>=quota || !vpage[layer][eb]) break;
            activeQuota=limits[b+1];
        }
        const unsigned kept=activeQuota+unsigned(borrow);
        auto address=[&](unsigned s){return s==activeQuota?layer:uniqueMax+s;};
        auto slotRef=[&](unsigned s)->Slot&{return s==activeQuota?row[quota]:row[s];};
        unsigned overflow=borrow?layers:0;

        auto &score=recent[layer];
        for(auto &v:score) v=(5*v)>>3;
        unsigned missing[uniqueMax],count=0;
        for(unsigned j=0;j<routes*n;++j) {
            unsigned id=indices[j];
            if(id>=256) throw runtime_error("Invalid router result");
            score[id]+=16*(routes-j%routes);
            if(remap[id]!=-1) continue;
            score[id]+=64;
            for(unsigned s=0;s<kept;++s) if(slotRef(s).id==int(id)){
                slotRef(s).last=step;
                remap[id]=address(s);
                break;
            }
            if(remap[id]<0){
                remap[id]=-2;
                missing[count++]=id;
            }
        }
        if(count>1 && kept) std::sort(missing,missing+count,[&](unsigned a,unsigned b){
            return score[a]!=score[b]?score[a]>score[b]:a<b;
        });
        auto &soft=spare[layer];
        const bool active=count && borrow && budget.slots && soft.begin(budget.slots,remap,step);
        unsigned loads=0;
        unsigned need[uniqueMax];
        bool isDiskMiss[256]={};
        auto g=[&](unsigned slot){return slice(layer,0,slot);};
        auto u=[&](unsigned slot){return slice(layer,1,slot);};
        auto d=[&](unsigned slot){return slice(layer,2,slot);};
        for(unsigned m=0;m<count;++m){
            unsigned id=missing[m];
            unsigned victim=kept;
            int lowest=score[id];
            for(unsigned s=0;s<kept;++s){
                if(slotRef(s).last==step) continue;
                if(slotRef(s).id<0){victim=s;break;}
                int value=score[slotRef(s).id];
                if(value<lowest || (value==lowest && (victim==kept || slotRef(s).last<slotRef(victim).last))){
                    victim=s;
                    lowest=value;
                }
            }
            unsigned slot;
            if(victim<kept) {
                slot=address(victim);
                if(active && slotRef(victim).id>=0)
                    soft.save(slotRef(victim).id,step,g(slot),u(slot),d(slot));
                slotRef(victim)={int(id),step};
            } else slot=overflow++;
            remap[id]=slot;
            if(active && soft.load(id,victim<kept,g(slot),u(slot),d(slot))){
                ++spareHits;
                continue;
            }
            isDiskMiss[id]=true;
            need[loads++]=id;
        }
        scratchUsed=std::max(scratchUsed,overflow);
        misses+=loads;
        uint64_t hitBits=0,missBits=0;
        for(unsigned j=0;j<routes*n;++j) {
            unsigned orig=indices[j];
            if(isDiskMiss[orig]) missBits|=1ULL<<j;
            else hitBits|=1ULL<<j;
            indices[j]=unsigned(remap[orig]);
        }
        const Quad allMask={~0u,~0u,1u,0u};
        const Quad hitMask={uint32_t(hitBits),uint32_t(hitBits>>32),1u,0u};
        const Quad missMask={uint32_t(missBits),uint32_t(missBits>>32),0u,0u};
        if(!loads){
            gpu.start();
            gateFn(allMask);
            downFn(allMask);
        } else if(packed.file>=0){
            Packed::Batch batch;
            batch.file=packed.file;
            batch.count=loads;
            for(unsigned m=0;m<loads;++m){
                unsigned id=need[m],slot=remap[id];
                auto offset=Packed::header+(layer*256+id)*perExpert;
                batch.jobs[m]={off_t(offset),{{g(slot),gateBytes},{u(slot),gateBytes},{d(slot),downBytes}}};
            }
            gpu.start();
            gateFn(hitMask);
            downFn(hitMask);
            gpu.commit();
            batch.read();
            gpu.start();
            gateFn(missMask);
            downFn(missMask);
        } else {
            if(loads>1) std::sort(need,need+loads);
            Work io(fd,loads);
            for(unsigned m=0;m<loads;++m){
                unsigned id=need[m],slot=remap[id];
                io.add(m,{g(slot),gateBytes,disk[layer][0]+id*gateBytes,source[layer][0]},
                         {u(slot),gateBytes,disk[layer][1]+id*gateBytes,source[layer][1]},
                         {d(slot),downBytes,disk[layer][2]+id*downBytes,source[layer][2]});
            }
            io.runOverlapped(gpu,
                [&]{ gateFn(hitMask); downFn(hitMask); },
                [&]{ gateFn(missMask); });
            downFn(missMask);
        }
        if(active) {
            for(unsigned m=0;m<loads;++m){
                unsigned id=need[m],slot=remap[id];
                if(slot>=layers && slot<uniqueMax)
                    soft.save(id,step,g(slot),u(slot),d(slot));
            }
            soft.release();
        }
    }

    // Stream each active expert of a layer at most once across an N-token
    // prefill chunk, grouping tokens per expert and double-buffering coalesced
    // sequential SSD reads across the two 32-slot halves of the scratch pool.
    // Returns false if cancelled before completion. Leaves gpu.start() active
    // on true so the caller can encode moe_sum and inject immediately.
    struct ReadBatch {
        vector<Read> reads;
        std::atomic<unsigned> next{0};
        std::atomic<int> error{0};
        static void fetch(void *opaque,size_t){
            auto &b=*static_cast<ReadBatch *>(opaque);
            while(!b.error.load(std::memory_order_relaxed)){
                unsigned i=b.next.fetch_add(1,std::memory_order_relaxed);
                if(i>=b.reads.size()) return;
                auto r=b.reads[i];
                while(r.len){
                    ssize_t n=pread(r.source,r.out,r.len,r.offset);
                    if(n<0 && errno==EINTR) continue;
                    if(n<=0){
                        b.error.store(n<0?errno:EIO);
                        return;
                    }
                    r.out+=n; r.offset+=n; r.len-=n;
                }
            }
        }
        void run(){
            if(reads.empty()) return;
            const size_t workers=std::min<size_t>(16,reads.size());
            dispatch_apply_f(workers,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),this,fetch);
            if(error) throw runtime_error(string("Expert read failed: ")+strerror(error));
        }
    };

    bool prefillLayer(Device &gpu,unsigned layer,const unsigned *expertsAll,unsigned N,
                      Buffer mixAll,Buffer midAll,Buffer projAll,
                      Buffer groupBuf[2],Buffer hitGroupBuf,
                      Buffer spanBuf[2],Buffer pairBuf[2],Buffer hitSpanBuf,Buffer hitPairBuf,
                      const Weights::LayerWeights &w,
                      const std::function<bool()> &cancelled){
        acquireVolatileLayer(gpu,layer);
        ++step;
        if(!layer) for(auto &r:hot) r[quota]=Slot{};
        scratchUsed=uniqueMax;
        unsigned activeQuota=std::min(quota,HotBudget::full);
        for(unsigned eb=0;eb<extBanks;++eb){
            const unsigned b=baseBanks+eb;
            if(limits[b]>=quota || !vpage[layer][eb]) break;
            activeQuota=limits[b+1];
        }
        Slot *row=hot[layer];
        auto &score=recent[layer];
        for(auto &v:score) v=(5*v)>>3;

        unsigned counts[256]={};
        uint32_t addedScore[256]={};
        for(unsigned t=0;t<N;++t){
            for(unsigned r=0;r<routes;++r){
                unsigned id=expertsAll[t*routes+r];
                if(id>=256) throw runtime_error("Invalid router result");
                ++counts[id];
                addedScore[id]+=16*(routes-r);
            }
        }
        unsigned offsets[257]={};
        for(unsigned e=0;e<256;++e){
            offsets[e+1]=offsets[e]+counts[e];
            if(counts[e]){
                uint32_t s=uint32_t(score[e])+addedScore[e]+64u;
                score[e]=uint16_t(std::min<uint32_t>(65535u,s));
            }
        }
        vector<uint32_t> pairToken(size_t(N)*routes), pairSlot(size_t(N)*routes);
        unsigned cursor[256];
        std::copy_n(offsets,256,cursor);
        for(unsigned t=0;t<N;++t){
            for(unsigned r=0;r<routes;++r){
                unsigned id=expertsAll[t*routes+r];
                unsigned k=cursor[id]++;
                pairToken[k]=t;
                pairSlot[k]=t*9+r;
            }
        }

        // Partition active experts into cache hits (already resident) and misses
        // (kept in ascending expert ID order for sequential SSD reads).
        int slotOf[256];
        std::fill_n(slotOf,256,-1);
        unsigned hitExperts[256], hitCount=0;
        unsigned missExperts[256], missCount=0;
        for(unsigned e=0;e<256;++e){
            if(!counts[e]) continue;
            int found=-1;
            for(unsigned s=0;s<activeQuota;++s) if(row[s].id==int(e)){
                row[s].last=step;
                found=int(uniqueMax+s);
                break;
            }
            if(found>=0){
                slotOf[e]=found;
                hitExperts[hitCount++]=e;
            } else {
                missExperts[missCount++]=e;
            }
        }

        // Choose which high-value misses to promote directly into unpinned
        // retained slots so decoding starts with a warm cache.
        int promoSlot[256];
        std::fill_n(promoSlot,256,-1);
        if(missCount && activeQuota){
            unsigned ranked[256];
            std::copy_n(missExperts,missCount,ranked);
            std::sort(ranked,ranked+missCount,[&](unsigned a,unsigned b){
                return score[a]!=score[b]?score[a]>score[b]:a<b;
            });
            bool claimed[maxHot]={};
            for(unsigned s=0;s<activeQuota;++s) if(row[s].last==step) claimed[s]=true;
            for(unsigned m=0;m<missCount;++m){
                unsigned id=ranked[m];
                unsigned victim=activeQuota;
                int lowest=score[id];
                for(unsigned s=0;s<activeQuota;++s){
                    if(claimed[s]) continue;
                    if(row[s].id<0){victim=s;break;}
                    int val=score[row[s].id];
                    if(val<lowest || (val==lowest && (victim==activeQuota || row[s].last<row[victim].last))){
                        victim=s;
                        lowest=val;
                    }
                }
                if(victim<activeQuota){
                    claimed[victim]=true;
                    promoSlot[id]=int(victim);
                }
            }
        }

        const bool useSgemm=(N>=32 && gpu.fast.moe_span_gate_up_v2[int(quant)] &&
                             gpu.fast.moe_span_down_v2[int(quant)]);
        auto packWave=[&](const unsigned *list,unsigned count,const int *slots,
                          MoEGroupSpan *spanDst,MoETokenSlot *pairDst,MoEGroupItem *singleDst,
                          unsigned &spanCount,unsigned &singleCount){
            spanCount=0; singleCount=0;
            unsigned pairOff=0;
            for(unsigned i=0;i<count;++i){
                unsigned e=list[i];
                uint32_t mapped=uint32_t(slots[e]);
                unsigned c=counts[e];
                if(useSgemm && c>=4){
                    for(unsigned p=offsets[e];p<offsets[e+1];p+=32){
                        unsigned sc=std::min(32u,offsets[e+1]-p);
                        if(sc>=4){
                            spanDst[spanCount++]={mapped,pairOff,sc,0};
                            for(unsigned q=0;q<sc;++q)
                                pairDst[pairOff++]={pairToken[p+q],pairSlot[p+q]};
                        } else {
                            for(unsigned q=0;q<sc;++q)
                                singleDst[singleCount++]={mapped,pairToken[p+q],pairSlot[p+q]};
                        }
                    }
                } else {
                    for(unsigned p=offsets[e];p<offsets[e+1];++p)
                        singleDst[singleCount++]={mapped,pairToken[p],pairSlot[p]};
                }
            }
        };

        const int qi=int(quant);
        auto gPipe=gpu.fast.moe_group_gate_up_v2[qi];
        auto dPipe=gpu.fast.moe_group_down_v2[qi];
        auto sgPipe=gpu.fast.moe_span_gate_up_v2[qi];
        auto sdPipe=gpu.fast.moe_span_down_v2[qi];
        auto dispatchWave=[&](Buffer spBuf,Buffer prBuf,unsigned spanCount,
                              Buffer itemsBuf,unsigned singleCount){
            if(spanCount){
                gpu.runPipe(sgPipe,128,16,{mixAll,spBuf,prBuf,Buffer{gates},Buffer{ups},midAll,
                        retained(layer,0),retained(layer,1),retained(layer,2),retained(layer,3),retained(layer,4),
                        retained(layer,5),retained(layer,6),retained(layer,7),retained(layer,8),retained(layer,9)},
                        {},spanCount,1,false);
                gpu.runPipe(sdPipe,128,32,{midAll,spBuf,prBuf,Buffer{downs},projAll,
                        retained(layer,0),retained(layer,1),retained(layer,2),retained(layer,3),retained(layer,4),
                        retained(layer,5),retained(layer,6),retained(layer,7),retained(layer,8),retained(layer,9)},
                        {},spanCount,1,false);
            }
            if(singleCount){
                gpu.runPipe(gPipe,64,128,{mixAll,itemsBuf,Buffer{gates},Buffer{ups},midAll,
                        retained(layer,0),retained(layer,1),retained(layer,2),retained(layer,3),retained(layer,4),
                        retained(layer,5),retained(layer,6),retained(layer,7),retained(layer,8),retained(layer,9)},
                        {},singleCount,1,false);
                gpu.runPipe(dPipe,64,256,{midAll,itemsBuf,Buffer{downs},projAll,
                        retained(layer,0),retained(layer,1),retained(layer,2),retained(layer,3),retained(layer,4),
                        retained(layer,5),retained(layer,6),retained(layer,7),retained(layer,8),retained(layer,9)},
                        {},singleCount,1,false);
            }
        };

        // Wave 0 on GPU: shared expert for all N tokens + all cache-hit experts.
        unsigned hitSpans=0, hitSingles=0;
        packWave(hitExperts,hitCount,slotOf,hitSpanBuf.data<MoEGroupSpan>(),
                 hitPairBuf.data<MoETokenSlot>(),hitGroupBuf.data<MoEGroupItem>(),hitSpans,hitSingles);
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
        dispatchWave(hitSpanBuf,hitPairBuf,hitSpans,hitGroupBuf,hitSingles);
        gpu.commit();

        // Stream missing experts in double-buffered 32-expert waves with coalesced sequential I/O.
        misses+=missCount;
        id<MTLCommandBuffer> bankCmd[2]={nil,nil};
        constexpr unsigned waveWidth=uniqueMax/2;
        for(unsigned wStart=0,wIdx=0;wStart<missCount;wStart+=waveWidth,++wIdx){
            if(cancelled && cancelled()){
                gpu.drain();
                return false;
            }
            const unsigned b=wIdx&1;
            if(bankCmd[b]){
                [bankCmd[b] waitUntilCompleted];
                auto st=bankCmd[b].status;
                auto err=bankCmd[b].error;
                bankCmd[b]=nil;
                if(st!=MTLCommandBufferStatusCompleted)
                    throw runtime_error(err?err.localizedDescription.UTF8String:"Metal wave failed");
            }
            const unsigned wCount=std::min(waveWidth,missCount-wStart);
            const unsigned *wList=missExperts+wStart;
            unsigned scratchNext=b*waveWidth;
            for(unsigned i=0;i<wCount;++i){
                unsigned id=wList[i];
                if(promoSlot[id]>=0){
                    // Invalidate before reading so an I/O failure never leaves a stale ID.
                    row[promoSlot[id]]=Slot{};
                    slotOf[id]=int(uniqueMax+unsigned(promoSlot[id]));
                } else {
                    slotOf[id]=int(scratchNext++);
                }
            }
            if(packed.file>=0){
                Packed::Batch batch;
                batch.file=packed.file;
                batch.count=wCount;
                for(unsigned i=0;i<wCount;++i){
                    unsigned id=wList[i], slot=unsigned(slotOf[id]);
                    auto offset=Packed::header+(layer*256+id)*perExpert;
                    batch.jobs[i]={off_t(offset),{{slice(layer,0,slot),gateBytes},
                                                  {slice(layer,1,slot),gateBytes},
                                                  {slice(layer,2,slot),downBytes}}};
                }
                batch.read();
            } else {
                ReadBatch io;
                io.reads.reserve(3*wCount);
                constexpr size_t maxCoalesce=4u<<20;
                for(unsigned part=0;part<3;++part){
                    const size_t stride=part==2?downBytes:gateBytes;
                    const int srcFd=source[layer][part];
                    const size_t baseOff=disk[layer][part];
                    for(unsigned i=0;i<wCount;++i){
                        unsigned id=wList[i], slot=unsigned(slotOf[id]);
                        unsigned char *dst=slice(layer,part,slot);
                        size_t off=baseOff+size_t(id)*stride;
                        if(!io.reads.empty()){
                            auto &prev=io.reads.back();
                            if(prev.source==srcFd && prev.offset+prev.len==off &&
                               prev.out+prev.len==dst && prev.len+stride<=maxCoalesce){
                                prev.len+=stride;
                                continue;
                            }
                        }
                        io.reads.push_back({dst,stride,off,srcFd});
                    }
                }
                io.run();
            }
            for(unsigned i=0;i<wCount;++i){
                unsigned id=wList[i];
                if(promoSlot[id]>=0) row[promoSlot[id]]={int(id),step};
            }
            unsigned wSpans=0, wSingles=0;
            packWave(wList,wCount,slotOf,spanBuf[b].data<MoEGroupSpan>(),
                     pairBuf[b].data<MoETokenSlot>(),groupBuf[b].data<MoEGroupItem>(),wSpans,wSingles);
            gpu.start();
            dispatchWave(spanBuf[b],pairBuf[b],wSpans,groupBuf[b],wSingles);
            bankCmd[b]=gpu.commitTracked();
        }
        gpu.start();
        return true;
    }

    template<class Func>
    void gather(Device &gpu,unsigned layer, Buffer ids, unsigned n,Func gate){
        auto *indices=ids.data<unsigned>();
        int remap[256];
        std::fill_n(remap,256,-1);
        Slot *row=hot[layer];
        ++step;
        // At most 24 scratch slots are needed for short batches. Lend the
        // other 40 to the layers until a larger batch reclaims them. Clear
        // every loan before that batch can overwrite any of those slots.
        // Even the zero-retention pool already owns these 64 staging slots.
        const bool borrow=routes*n+layers<=uniqueMax;
        if(!borrow && !layer) for(auto &r:hot) r[quota]=Slot{};
        const unsigned kept=quota+unsigned(borrow);
        auto address=[&](unsigned s){return s==quota?layer:uniqueMax+s;};
        unsigned overflow=borrow?layers:0;

        // Discount old routes and give greater weight to high-ranked picks.
        // Scores only affect placement. We still load every selected expert.
        auto &score=recent[layer];
        for(auto &v:score) v=(5*v)>>3;
        unsigned missing[uniqueMax],count=0;
        for(unsigned j=0;j<routes*n;++j) {
            unsigned id=indices[j];
            if(id>=256) throw runtime_error("Invalid router result");
            score[id]+=16*(routes-j%routes);
            if(remap[id]!=-1) continue;
            score[id]+=64;
            // Pin hits before choosing any victims, even for late rows.
            for(unsigned s=0;s<kept;++s) if(row[s].id==int(id)){
                row[s].last=step;
                remap[id]=address(s);
                break;
            }
            if(remap[id]<0){
                remap[id]=-2;
                missing[count++]=id;
            }
        }
        if(count>1 && kept) std::sort(missing,missing+count,[&](unsigned a,unsigned b){
            return score[a]!=score[b]?score[a]>score[b]:a<b;
        });
        auto &soft=spare[layer];
        const bool active=count && borrow && soft.begin(budget.slots,remap,step);
        unsigned loads=0;
        unsigned need[uniqueMax];
        auto g=[&](unsigned slot){return slice(layer,0,slot);};
        auto u=[&](unsigned slot){return slice(layer,1,slot);};
        auto d=[&](unsigned slot){return slice(layer,2,slot);};
        for(unsigned m=0;m<count;++m){
            unsigned id=missing[m];
            unsigned victim=kept;
            int lowest=score[id];
            for(unsigned s=0;s<kept;++s){
                if(row[s].last==step) continue;
                if(row[s].id<0){victim=s;break;}
                int value=score[row[s].id];
                if(value<lowest || (value==lowest && (victim==kept || row[s].last<row[victim].last))){
                    victim=s;
                    lowest=value;
                }
            }
            unsigned slot;
            if(victim<kept) {
                slot=address(victim);
                if(active && row[victim].id>=0)
                    soft.save(row[victim].id,step,g(slot),u(slot),d(slot));
                row[victim]={int(id),step};
            } else slot=overflow++;
            remap[id]=slot;
            if(active && soft.load(id,victim<kept,g(slot),u(slot),d(slot))){
                ++spareHits;
                continue;
            }
            need[loads++]=id;
        }
        scratchUsed=std::max(scratchUsed,overflow);
        misses+=loads;
        for(unsigned j=0;j<routes*n;++j) indices[j]=unsigned(remap[indices[j]]);
        if(packed.file>=0){
            Packed::Batch batch;
            batch.file=packed.file;
            batch.count=loads;
            for(unsigned m=0;m<loads;++m){
                unsigned id=need[m],slot=remap[id];
                auto offset=Packed::header+(layer*256+id)*perExpert;
                batch.jobs[m]={off_t(offset),{{g(slot),gateBytes},{u(slot),gateBytes},{d(slot),downBytes}}};
            }
            batch.read();
            gpu.start();
            gate();
        } else {
            if(loads>1) std::sort(need,need+loads);
            Work io(fd,loads);
            for(unsigned m=0;m<loads;++m){
                unsigned id=need[m],slot=remap[id];
                io.add(m,{g(slot),gateBytes,disk[layer][0]+id*gateBytes,source[layer][0]},
                         {u(slot),gateBytes,disk[layer][1]+id*gateBytes,source[layer][1]},
                         {d(slot),downBytes,disk[layer][2]+id*downBytes,source[layer][2]});
            }
            io.run(gpu,gate);
        }
        if(active) {
            for(unsigned m=0;m<loads;++m){
                unsigned id=need[m],slot=remap[id];
                if(slot>=layers && slot<uniqueMax)
                    soft.save(id,step,g(slot),u(slot),d(slot));
            }
            soft.release();
        }
    }
};

// Place Q8 slots in a dedicated cache buffer when memory allows (eliminating
// target scratch collisions and dramatically improving draft hit rates), or
// fall back to the end of the shared scratch buffers under tight memory.
struct DraftExperts {
    static constexpr size_t q8Bytes=ExpertCache::q8Bytes;
    static constexpr unsigned count=ExpertCache::routes, maxCache=128;
    int fd=-1;
    size_t proposals=0,misses=0;
    size_t disk[3]={};
    // Dedicated cache pool (0 = fallback to scratch tail). Kept non-volatile
    // during active turns and marked volatile while idle in keepWarm mode.
    unsigned capacity=0,step=0;
    bool isVolatile=false;
    id<MTLBuffer> poolG=nil,poolU=nil,poolD=nil;
    ExpertCache::Slot slotsState[maxCache];
    std::array<uint16_t,256> recent{};
    size_t bytes() const {return poolG?3*poolG.length:0;}
    size_t volatileBytes() const {return isVolatile?bytes():0;}
    void releaseVolatile(){}
    void parkVolatile(){
        if(!capacity || isVolatile) return;
        if(poolG) [poolG setPurgeableState:MTLPurgeableStateVolatile];
        if(poolU) [poolU setPurgeableState:MTLPurgeableStateVolatile];
        if(poolD) [poolD setPurgeableState:MTLPurgeableStateVolatile];
        isVolatile=true;
    }
    void acquireVolatile(){
        if(!capacity || !isVolatile) return;
        bool lost=false;
        for(id<MTLBuffer> b:{poolG,poolU,poolD}){
            auto prev=[b setPurgeableState:MTLPurgeableStateNonVolatile];
            if(prev!=MTLPurgeableStateVolatile && prev!=MTLPurgeableStateNonVolatile) lost=true;
        }
        if(lost) std::fill_n(slotsState,maxCache,ExpertCache::Slot{});
        isVolatile=false;
    }
    void resize(Device &gpu,unsigned keep){
        if(keep>maxCache) keep=maxCache;
        if(keep==capacity) return;
        if(poolG){[poolG setPurgeableState:MTLPurgeableStateEmpty]; poolG=nil;}
        if(poolU){[poolU setPurgeableState:MTLPurgeableStateEmpty]; poolU=nil;}
        if(poolD){[poolD setPurgeableState:MTLPurgeableStateEmpty]; poolD=nil;}
        std::fill_n(slotsState,maxCache,ExpertCache::Slot{});
        capacity=0;
        isVolatile=false;
        if(!keep) return;
        const size_t len=keep*q8Bytes;
        poolG=[gpu.dev newBufferWithLength:len options:MTLResourceStorageModeShared];
        poolU=[gpu.dev newBufferWithLength:len options:MTLResourceStorageModeShared];
        poolD=[gpu.dev newBufferWithLength:len options:MTLResourceStorageModeShared];
        if(!poolG || !poolU || !poolD){
            if(poolG){[poolG setPurgeableState:MTLPurgeableStateEmpty]; poolG=nil;}
            if(poolU){[poolU setPurgeableState:MTLPurgeableStateEmpty]; poolU=nil;}
            if(poolD){[poolD setPurgeableState:MTLPurgeableStateEmpty]; poolD=nil;}
            return;
        }
        capacity=keep;
    }
    DraftExperts(){
        for(const auto &t:mtpTensors){
            if(!strstr(t.key,"_exps.weight")) continue;
            unsigned part=strstr(t.key,"gate_")?0:strstr(t.key,"up_")?1:2;
            if(t.type!=8 || t.width!=(part==2?512u:2048u) || t.rows!=(part==2?2048u:512u)
               || t.offset>mtpInfo.size-256*q8Bytes || disk[part])
                throw runtime_error("Unexpected MTP expert layout");
            disk[part]=t.offset;
        }
        for(size_t off:disk) if(!off) throw runtime_error("Missing MTP experts");
        fd=open(mtpInfo.path,O_RDONLY|O_CLOEXEC);
        if(fd<0) throw runtime_error("Cannot open MTP experts");
        if(fcntl(fd,F_NOCACHE,1)<0 || fcntl(fd,F_RDAHEAD,0)<0){
            close(fd);fd=-1;
            throw runtime_error("Cannot configure uncached MTP reads");
        }
    }
    DraftExperts(const DraftExperts&)=delete;
    ~DraftExperts(){if(fd>=0) close(fd);}
    template<class GateFn,class DownFn>
    void gatherOverlapped(Device &gpu,ExpertCache &c,Buffer ids,GateFn gateFn,DownFn downFn) {
        auto *indices=ids.data<unsigned>();
        if(capacity>=count){
            acquireVolatile();
            ++step;
            for(auto &v:recent) v=(5*v)>>3;
            unsigned mapped[count],needRank[count],loads=0;
            uint32_t hitBits=0,missBits=0;
            for(unsigned rank=0;rank<count;++rank){
                unsigned id=indices[rank];
                if(id>=256) throw runtime_error("Invalid MTP router result");
                recent[id]+=16*(count-rank)+64;
                unsigned found=capacity;
                for(unsigned s=0;s<capacity;++s) if(slotsState[s].id==int(id)){
                    slotsState[s].last=step;
                    found=s;
                    break;
                }
                if(found<capacity){
                    mapped[rank]=found;
                    hitBits|=1u<<rank;
                } else {
                    mapped[rank]=capacity;
                    needRank[loads++]=rank;
                    missBits|=1u<<rank;
                }
            }
            Buffer gBuf{poolG},uBuf{poolU},dBuf{poolD};
            ExpertCache::Work io(fd,loads);
            for(unsigned m=0;m<loads;++m){
                unsigned rank=needRank[m];
                unsigned id=indices[rank];
                unsigned victim=capacity;
                int lowest=recent[id];
                for(unsigned s=0;s<capacity;++s){
                    if(slotsState[s].last==step) continue;
                    if(slotsState[s].id<0){victim=s;break;}
                    int val=recent[slotsState[s].id];
                    if(victim==capacity || val<lowest || (val==lowest && slotsState[s].last<slotsState[victim].last)){
                        victim=s;
                        lowest=val;
                    }
                }
                if(victim==capacity){
                    // Fallback: pick any slot not pinned in this step.
                    for(unsigned s=0;s<capacity;++s) if(slotsState[s].last!=step){victim=s;break;}
                }
                slotsState[victim]={int(id),step};
                mapped[rank]=victim;
                auto slice=[&](unsigned part,Buffer b)->ExpertCache::Read{
                    return {b.data<unsigned char>()+victim*q8Bytes,q8Bytes,disk[part]+id*q8Bytes};
                };
                io.add(m,slice(0,gBuf),slice(1,uBuf),slice(2,dBuf));
            }
            std::copy_n(mapped,count,indices);
            const Quad allMask={0xffu,0u,1u,0u};
            const Quad hitMask={hitBits,0u,1u,0u};
            const Quad missMask={missBits,0u,0u,0u};
            if(!loads){
                gpu.start();
                gateFn(gBuf,uBuf,allMask);
                downFn(dBuf,allMask);
            } else {
                try {
                    io.runOverlapped(gpu,
                        [&]{ gateFn(gBuf,uBuf,hitMask); downFn(dBuf,hitMask); },
                        [&]{ gateFn(gBuf,uBuf,missMask); });
                } catch(...) {
                    for(unsigned m=0;m<loads;++m) slotsState[mapped[needRank[m]]]=ExpertCache::Slot{};
                    throw;
                }
                downFn(dBuf,missMask);
            }
            misses+=loads;
            ++proposals;
            return;
        }
        // Tight-memory fallback using the shared scratch tail.
        std::array<Buffer,3> dst={{
            {c.gates,c.gates.length-count*q8Bytes},
            {c.ups,c.ups.length-count*q8Bytes},
            {c.downs,c.downs.length-count*q8Bytes}
        }};
        size_t safe=std::min(c.gates.length-c.scratchUsed*c.gateBytes,
                             c.downs.length-c.scratchUsed*c.downBytes);
        auto mapping=c.draftIDs;
        for(unsigned slot=0;slot<count;++slot)
            if((count-slot)*q8Bytes>safe) mapping[slot]=ExpertCache::invalid;
        unsigned slots[count],loads=0;
        bool pinned[count]={};
        uint32_t hitBits=0,missBits=0;
        for(unsigned rank=0;rank<count;++rank){
            unsigned id=indices[rank];
            if(id>=256) throw runtime_error("Invalid MTP router result");
            unsigned slot=std::find(mapping.begin(),mapping.end(),id)-mapping.begin();
            slots[rank]=slot;
            if(slot<count) { pinned[slot]=true; hitBits|=1u<<rank; }
            else { ++loads; missBits|=1u<<rank; }
        }
        ExpertCache::Work io(fd,loads);
        unsigned next=count,read=0;
        for(unsigned rank=0;rank<count;++rank){
            if(slots[rank]<count) continue;
            do { --next; } while(pinned[next]);
            unsigned id=indices[rank];
            slots[rank]=next;
            mapping[next]=id;
            auto slice=[&](unsigned part)->ExpertCache::Read{
                return {dst[part].data<unsigned char>()+next*q8Bytes,q8Bytes,disk[part]+id*q8Bytes};
            };
            io.add(read++,slice(0),slice(1),slice(2));
        }
        c.draftIDs.fill(ExpertCache::invalid);
        std::copy_n(slots,count,indices);
        const Quad allMask={0xffu,0u,1u,0u};
        const Quad hitMask={hitBits,0u,1u,0u};
        const Quad missMask={missBits,0u,0u,0u};
        if(!loads){
            gpu.start();
            gateFn(dst[0],dst[1],allMask);
            downFn(dst[2],allMask);
        } else {
            io.runOverlapped(gpu,
                [&]{ gateFn(dst[0],dst[1],hitMask); downFn(dst[2],hitMask); },
                [&]{ gateFn(dst[0],dst[1],missMask); });
            downFn(dst[2],missMask);
        }
        c.draftIDs=mapping;
        c.scratchUsed=0;
        misses+=loads;
        ++proposals;
    }
    template<class Func>
    Buffer gather(Device &gpu,ExpertCache &c,Buffer ids,Func gate) {
        std::array<Buffer,3> dst={{
            {c.gates,c.gates.length-count*q8Bytes},
            {c.ups,c.ups.length-count*q8Bytes},
            {c.downs,c.downs.length-count*q8Bytes}
        }};
        // A draft slot survives only if all three slices are beyond the
        // target high-water mark, including any padding after slot 63.
        size_t safe=std::min(c.gates.length-c.scratchUsed*c.gateBytes,
                             c.downs.length-c.scratchUsed*c.downBytes);
        auto mapping=c.draftIDs;
        for(unsigned slot=0;slot<count;++slot)
            if((count-slot)*q8Bytes>safe) mapping[slot]=ExpertCache::invalid;
        auto *indices=ids.data<unsigned>();
        unsigned slots[count],loads=0;
        bool pinned[count]={};
        for(unsigned rank=0;rank<count;++rank){
            unsigned id=indices[rank];
            if(id>=256) throw runtime_error("Invalid MTP router result");
            unsigned slot=std::find(mapping.begin(),mapping.end(),id)-mapping.begin();
            slots[rank]=slot;
            if(slot<count) pinned[slot]=true;
            else ++loads;
        }
        ExpertCache::Work io(fd,loads);
        unsigned next=count,read=0;
        for(unsigned rank=0;rank<count;++rank){
            if(slots[rank]<count) continue;
            // At least one slot is free for each remaining miss.
            do { --next; } while(pinned[next]);
            unsigned id=indices[rank];
            slots[rank]=next;
            mapping[next]=id;
            auto slice=[&](unsigned part)->ExpertCache::Read{
                return {dst[part].data<unsigned char>()+next*q8Bytes,q8Bytes,disk[part]+id*q8Bytes};
            };
            io.add(read++,slice(0),slice(1),slice(2));
        }
        // A failed or interrupted read must never leave a stale hit.
        c.draftIDs.fill(ExpertCache::invalid);
        std::copy_n(slots,count,indices);
        io.run(gpu,[&]{gate(dst[0],dst[1]);});
        c.draftIDs=mapping;
        c.scratchUsed=0;
        misses+=loads;
        ++proposals;
        return dst[2];
    }
};

// Destroy Metal views before their mappings. Only Hybrid needs staging,
// the packed file and per-layer caches. Preloaded experts run directly.
struct ActiveWeights {
    Mapping coreFile,mtpFile,tailFile;
    Engram ple;
    Weights model;
    std::unique_ptr<ExpertCache> cache;
    std::unique_ptr<DraftExperts> proposer;
    explicit ActiveWeights(Device &gpu,bool draft,unsigned quota,ModelConfig config={},
                           const LoadProgress &progress={}):
        ple(config.quant,config.mode==LoadMode::Full?progress:LoadProgress{}){
        config.requireLayout();
        if(config.streamed()==bool(progress)) throw runtime_error("Invalid preload configuration");
        if(config.quant==Quant::Q4){
            Mapping().openVerified(q4Info);
            model.load(coreFile,gpu,part2Info,part2Tensors,progress);
            model.load(tailFile,gpu,part3Info,part3Tensors,progress);
        }else if(config.quant==Quant::IQ2){
            model.load(coreFile,gpu,iq2Info,iq2Tensors,progress);
        }else{
            model.load(coreFile,gpu,iq3Info,iq3Tensors,progress);
        }
        if(draft) model.load(mtpFile,gpu,mtpInfo,mtpTensors,progress);
        model.resolve();
        if(config.streamed()){
            if(draft) proposer=std::make_unique<DraftExperts>();
            cache=std::make_unique<ExpertCache>(gpu,quota,config.quant);
            const unsigned maxDraft=config.quant==Quant::Q4 ? 64u : 128u;
            if(proposer && quota>=8) proposer->resize(gpu,quota>=32?maxDraft:quota>=16?64:32);
        }
    }
};
}
