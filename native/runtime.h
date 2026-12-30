#pragma once
#import <Metal/Metal.h>
#include <CommonCrypto/CommonDigest.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/mount.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <chrono>
#include <cerrno>
#include <functional>
#include <unistd.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <iostream>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>

namespace q4 {
using std::string;
using std::vector;
using std::runtime_error;
constexpr unsigned Vocab=248320, MaxBatch=8;
struct FileInfo { const char *path; size_t size, header; const char *sha; };
struct TensorInfo { const char *key; size_t offset; unsigned type, width, rows; };
#include "layout.inc"
enum class Quant { IQ3, Q4, IQ2 };
enum class ModelFamily { Qwen, Muse, Gemma };
enum class LoadMode { Hybrid, Core, Full };
constexpr const char *quantName(Quant q){return q==Quant::Q4?"Q4_K_M":q==Quant::IQ3?"IQ3":"IQ2";}
constexpr const char *modeName(LoadMode m){
    return m==LoadMode::Full?"Full model in RAM":m==LoadMode::Core?"Core in RAM":"Hybrid";
}
constexpr const FileInfo &tokenizerFile(Quant q){return q==Quant::Q4?q4Info:q==Quant::IQ3?iq3Info:iq2Info;}
#ifdef QWEN_Q4
constexpr Quant defaultQuant=Quant::Q4;
constexpr auto shaderPath="build-native/q4/qwen.metal";
#else
constexpr Quant defaultQuant=Quant::IQ3;
constexpr auto shaderPath="build-native/qwen.metal";
#endif
constexpr auto &coreInfo=tokenizerFile(defaultQuant);
// These single-file GGUFs share one vocabulary and chat template. The
// first three tensors precede blk.0 and stay file-backed in Core mode.
struct MuseFile {
    const char *key,*format;
    FileInfo file;
    size_t firstBlock; // relative to the GGUF data section
};
constexpr MuseFile museQ4={"q4","Q4_K_M",{"models/Muse-Glimmer-1.5-30B-Q4_K_M.gguf",
    16935315776,13137984,"279c9a538fc9d41a00391a246a51bccefac3b0a350c0defd20c6a34bd17394da"},1859676416};
constexpr MuseFile museIQ3={"iq3","IQ3_S",{"models/Muse-Glimmer-1.5-30B-IQ3_S.gguf",
    12524101920,13138208,"754411dedd65f0ab06f98229a6459445e56a65a7b2f79f2ad21250ae98980516"},1681065984};
constexpr MuseFile museIQ2={"iq2","IQ2_XS",{"models/Muse-Glimmer-1.5-30B-IQ2_XS.gguf",
    8713868064,13138208,"592216b5217819212ea806658af9982ce70875983075fcfb81bee82bb679e23d"},1365871104};
// Gemma 4 E4B has one format. The QAT weights were trained for 4-bit use. The
// projector and draft head come from the same release.
constexpr FileInfo gemmaModel={"models/gemma-4-E4B-it-qat-UD-Q4_K_XL.gguf",
    4215695776,15822944,"50416df3c5b78c6d98dc9996cf87b30f64cdb13cdfc01ad7e89f95a25a8c9c44"};
constexpr FileInfo gemmaVision={"models/mmproj-gemma-4-E4B-it-qat-BF16.gguf",
    991552320,84672,"b85e1b5d8d4c30b3f1b91b0595c0a871a30bb78247bb45878a32207f6eb89287"};
constexpr FileInfo gemmaDraft={"models/mtp-gemma-4-E4B-it-qat-Q4_0.gguf",
    59678016,15786176,"fbeae645445f6bcd912c9d23c2c0288ab51dbdf7407f7a3e2250ee4556d096a5"};
constexpr size_t gemmaTableBytes=1585446912; // Per-layer embeddings, one row per token.
struct ResourcePause : runtime_error {using runtime_error::runtime_error;};
using LoadProgress=std::function<void(size_t)>;

struct Mapping {
    void *base=nullptr;
    size_t size=0;
    int fd=-1;
    Mapping()=default;
    Mapping(const Mapping &)=delete;
    void openFile(const char *path, size_t required, bool exact=true) {
        fd=open(path,O_RDONLY|O_CLOEXEC|O_NONBLOCK);
        struct stat st;
        if(fd<0) throw runtime_error(string("Cannot open ")+path);
        if(fstat(fd,&st) || !S_ISREG(st.st_mode) || size_t(st.st_size)<required || (exact && size_t(st.st_size)!=required)){
            throw runtime_error(string("Incompatible file ")+path);
        }
        size=required;
        base=mmap(nullptr,size,PROT_READ,MAP_PRIVATE,fd,0);
        if(base==MAP_FAILED){base=nullptr; throw runtime_error(string("Cannot map ")+path);}
    }
    void verify(size_t start, size_t length, const char *expected) {
        unsigned char bytes[32];
        CC_SHA256((const char*)base+start,(CC_LONG)length,bytes);
        char hex[65];
        for(int i=0;i<32;i++) snprintf(hex+i*2,3,"%02x",bytes[i]);
        if(strcmp(hex,expected)) throw runtime_error("Unexpected GGUF header. Check the selected model and its sidecars.");
    }
    void openVerified(const FileInfo &info){
        openFile(info.path,info.size);
        verify(0,info.header,info.sha);
    }
    // Keep absolute GGUF offsets, but never fault in the skipped spans. The
    // dense and expert Metal views borrow these same anonymous pages.
    void preload(std::initializer_list<std::pair<size_t,size_t>> ranges,const LoadProgress &progress){
        void *pages=mmap(nullptr,size,PROT_READ|PROT_WRITE,MAP_ANON|MAP_PRIVATE,-1,0);
        if(pages==MAP_FAILED) throw ResourcePause("Cannot allocate model memory. Select Hybrid.");
        munmap(base,size);
        base=pages;
        if(fcntl(fd,F_NOCACHE,1)<0) throw runtime_error("Cannot configure model preload.");
        for(auto [offset,end]:ranges){
            if(end>size || offset>end) throw runtime_error("Invalid model preload range.");
            while(offset<end){
                size_t count=std::min<size_t>(end-offset,16u<<20);
                auto n=pread(fd,(char *)base+offset,count,offset);
                if(n<0 && errno==EINTR) continue;
                if(n<=0) throw runtime_error("Model preload failed. Check the local files.");
                offset+=n;
                progress(n);
            }
        }
        if(mprotect(base,size,PROT_READ)) throw runtime_error("Cannot protect model weights.");
        close(fd); fd=-1;
    }
    ~Mapping(){if(base) munmap(base,size); if(fd>=0) close(fd);}
};

struct Engram {
    static constexpr size_t start=302031424, nrows=160003584, bytes=72*nrows;
    Mapping map;
    explicit Engram(Quant q=defaultQuant,const LoadProgress &progress={}) {
        if(q==Quant::Q4) map.openVerified(part2Info);
        else {
            map.openFile("models/ple-iq4nl-from-ggml-org.gguf",start+bytes,false);
            map.verify(start-96,96,"c3ff295ff465e4854c8ae1027f2003fbe4dc840bd3f79dd0d7a99f1cace11a6f");
        }
        if(progress) map.preload({{start,start+bytes}},progress);
        else madvise(map.base,map.size,MADV_RANDOM);
    }
    void rows(const vector<int>& tokens, unsigned pos, unsigned count, float *dest) const {
        static constexpr unsigned vocab[16]={10000019,10000079,10000103,10000121,10000139,10000141,10000169,10000189,
            10000223,10000229,10000247,10000253,10000261,10000271,10000303,10000339};
        static constexpr int8_t lut[16]={-127,-104,-83,-65,-49,-35,-22,-10,1,13,25,38,53,69,89,113};
        const unsigned char *stackSrc[16*MaxBatch];
        vector<const unsigned char *> heapSrc;
        const unsigned char **src=stackSrc;
        if(count>MaxBatch){
            heapSrc.resize(16*size_t(count));
            src=heapSrc.data();
        }
        for(unsigned j=0;j<count;j++){
            const unsigned t=pos+j, eos=248044;
            uint64_t prev=t ? tokens[t-1] : eos;
            uint64_t prev2=(t<2 || prev==eos) ? eos : tokens[t-2];
            uint64_t h=tokens[t]*23703573157769ULL ^ prev*20109073645365ULL;
            size_t offset=0;
            for(unsigned i=0;i<16;i++){
                if(i==8) h^=prev2*8052911324071ULL;
                src[16*j+i]=(const unsigned char*)map.base+start+72*(offset+h%vocab[i]);
                offset+=vocab[i];
            }
        }
        // At most 16 small, unrelated table reads per token. Let page faults overlap.
        // Touch both endpoints of each 72-byte row so rows straddling a 16 KiB
        // page boundary fault both pages in parallel.
        if(map.fd>=0) dispatch_apply_f(16*size_t(count),dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),
            src,[](void *p,size_t i){
                const auto *row=((const unsigned char **)p)[i];
                (void)*(const volatile unsigned char *)row;
                (void)*(const volatile unsigned char *)(row+71);
            });
        for(size_t i=0;i<16*size_t(count);i++){
            const unsigned char *block=src[i];
            for(int b=0;b<4;b++,block+=18,dest+=32){
                __fp16 scale;
                memcpy(&scale,block,sizeof(scale));
                for(int k=0;k<16;k++){
                    dest[k]=float(scale)*lut[block[2+k]&15];
                    dest[16+k]=float(scale)*lut[block[2+k]>>4];
                }
            }
        }
    }
};

struct ModelConfig {
    Quant quant=defaultQuant;
    LoadMode mode=LoadMode::Hybrid;
    ModelFamily family=ModelFamily::Qwen;
    static constexpr size_t GiB=1ULL<<30;
    bool qwen() const {return family==ModelFamily::Qwen;}
    bool muse() const {return family==ModelFamily::Muse;}
    bool gemma() const {return family==ModelFamily::Gemma;}
    static constexpr const char *gemmaFormat="QAT Q4_K_XL";
    const MuseFile &museFile() const {return quant==Quant::Q4?museQ4:quant==Quant::IQ3?museIQ3:museIQ2;}
    const char *name() const {return gemma()?"Gemma 4 E4B":muse()?"Muse Glimmer 1.5 30B":"Qwen4-35B-A3B";}
    const char *formatName() const {return gemma()?gemmaFormat:muse()?museFile().format:quantName(quant);}
    bool streamed() const {return mode==LoadMode::Hybrid;}
    size_t preloadBytes(bool draft=true) const {
        if(streamed()) return 0;
        if(gemma()) return gemmaModel.size-gemmaModel.header-(mode==LoadMode::Core?gemmaTableBytes:0);
        if(muse()){
            const auto &model=museFile();
            return model.file.size-model.file.header-(mode==LoadMode::Core?model.firstBlock:0);
        }
        const auto &core=tokenizerFile(quant);
        size_t size=quant==Quant::Q4?
            part2Info.size-part2Info.header-Engram::bytes+part3Info.size-part3Info.header:
            core.size-core.header;
        if(mode==LoadMode::Full) size+=Engram::bytes;
        return size+(draft?mtpInfo.size-mtpTensors[0].offset:0);
    }
    size_t requiredAvailable(bool draft=true) const {return streamed()?0:preloadBytes(draft)+2*GiB;}
    bool fits(uint64_t physical,bool draft=true) const {
        return streamed() || physical>=preloadBytes(draft)+4*GiB;
    }
    void requireLayout() const {
        if(!qwen()) throw runtime_error(string(name())+" requires the llama.cpp engine.");
        if(quant==Quant::IQ2 && !hasIQ2Layout)
            throw runtime_error("IQ2 is unavailable. Run ./make-iq2.sh with the original shards and importance matrix, then rebuild the app.");
        if((quant==Quant::Q4 && !hasQ4Layout) || (quant==Quant::IQ3 && !hasIQ3Layout))
            throw runtime_error(string("Install the ")+quantName(quant)+" files and rebuild to enable this format.");
    }
    void verifyFiles(bool draft=true) const {
        if(gemma()){
            for(const FileInfo *file:{&gemmaModel,&gemmaVision,&gemmaDraft}){
                if(access(file->path,F_OK) && errno==ENOENT)
                    throw runtime_error("Download Gemma 4 E4B here or run ./download-gemma.sh.");
                Mapping().openVerified(*file);
            }
            return;
        }
        if(muse()){
            const auto &model=museFile();
            if(access(model.file.path,F_OK) && errno==ENOENT)
                throw runtime_error(string("Download Muse ")+model.format+" here or run ./download-muse.sh "+model.key+".");
            Mapping().openVerified(model.file);
            return;
        }
        requireLayout();
        Mapping().openVerified(tokenizerFile(quant));
        Engram table(quant); // Also verifies shard 2 for Q4_K_M.
        if(quant==Quant::Q4) Mapping().openVerified(part3Info);
        if(draft) Mapping().openVerified(mtpInfo);
    }
};

// Slices are borrowed. Metal buffers are retained in Device for the entire session.
struct Buffer {
    __unsafe_unretained id<MTLBuffer> buf=nil;
    size_t offset=0;
    unsigned type=0, width=0, rows=0;
    Buffer add(size_t bytes) const { Buffer b=*this; b.offset+=bytes; return b; }
    template<class T=float> T *data() const {return (T*)((char*)buf.contents+offset);}
};
struct Pair { uint32_t x,y; };
struct Quad { uint32_t x,y,z,w; };
struct MoEGroupItem { uint32_t expert, token, slot; };
struct MoEGroupSpan { uint32_t expert, offset, count, pad; };
struct MoETokenSlot { uint32_t token, slot; };
// Check at batch boundaries so a local run yields under memory pressure.
inline void checkPressure() {
    using namespace std::chrono;
    static thread_local auto next=steady_clock::time_point{};
    if(steady_clock::now()<next) return;
    next=steady_clock::now()+seconds(1);
    for(unsigned retry=0;;++retry){
        struct statfs fs;
        if(statfs(".",&fs)==0 && uint64_t(fs.f_bavail)*fs.f_bsize<(5ULL<<30))
            throw ResourcePause("Less than 5 GiB disk space remains. Stopped to leave space for macOS swap.");
        int level=0;
        size_t length=sizeof(level);
        if(sysctlbyname("kern.memorystatus_vm_pressure_level",&level,&length,nullptr,0)!=0 || level<4) return;
        if(retry==8) throw ResourcePause("macOS reports critical memory pressure. The model is yielding memory to other apps.");
        usleep(500000);
    }
}
struct Device {
    id<MTLDevice> dev=MTLCreateSystemDefaultDevice();
    id<MTLCommandQueue> queue=[dev newCommandQueue];
    NSMutableArray *buffers=[NSMutableArray new];
    std::unordered_map<string,id<MTLComputePipelineState>> pipeline;
    id<MTLComputePipelineState> q8v2[MaxBatch]={}, bfv2[MaxBatch]={};
    struct FastPipes {
        id<MTLComputePipelineState> group_norm, hc_low, hc_mix, inject,
            ple_gate, ple_conv, join_mtp,
            q8_sgemm, bf_sgemm,
            gdn_prep, gdn_step_single, gdn_step_prefill, gdn_gate,
            qsa_prepare_ring, qsa_prepare_ring_vision, qsa_score, qsa_select,
            attn_prep, attn_prep_vision, attn_step,
            moe_router, moe_router_sgemm, moe_top8, moe_top8_direct, moe_sum,
            mtp_gate_up_cached, mtp_down_cached, mtp_gate_up_masked, mtp_down_masked,
            moe_gate_up[3], moe_down[3], moe_gate_up_v2[3], moe_down_v2[3],
            moe_group_gate_up[3], moe_group_down[3], moe_group_gate_up_v2[3], moe_group_down_v2[3],
            moe_span_gate_up[3], moe_span_down[3], moe_span_gate_up_v2[3], moe_span_down_v2[3],
            moe_shared_gate_up_sgemm, moe_shared_down_sgemm,
            moe_shared_gate_up[MaxBatch], moe_shared_down[MaxBatch];
    } fast{};
    id<MTLCommandBuffer> cmd, lastSubmitted;
    id<MTLComputeCommandEncoder> enc;
    Device(){
        if(!queue) throw runtime_error("Metal is unavailable");
        NSError *err=nil;
        NSString *path=[NSBundle.mainBundle pathForResource:@"qwen" ofType:@"metal"] ?: [NSString stringWithUTF8String:shaderPath];
        NSString *src=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&err];
        if(!src) throw runtime_error(err.localizedDescription.UTF8String);
        auto lib=[dev newLibraryWithSource:src options:nil error:&err];
        if(!lib) throw runtime_error(err.localizedDescription.UTF8String);
        for(NSString *name in lib.functionNames){
            auto fn=[lib newFunctionWithName:name];
            auto p=[dev newComputePipelineStateWithFunction:fn error:&err];
            if(!p) throw runtime_error(err.localizedDescription.UTF8String);
            if(p.threadExecutionWidth!=32) throw runtime_error("Metal SIMD width must be 32");
            pipeline[name.UTF8String]=p;
        }
        auto get=[&](const char *k)->id<MTLComputePipelineState>{
            auto it=pipeline.find(k);
            return it!=pipeline.end()?it->second:nil;
        };
        for(unsigned b=0;b<MaxBatch;++b){
            auto s=std::to_string(b+1);
            q8v2[b]=get(("q8v2_"+s).c_str());
            bfv2[b]=get(("bfv2_"+s).c_str());
        }
        fast={
            get("group_norm"), get("hc_low"), get("hc_mix"), get("inject"),
            get("ple_gate"), get("ple_conv"), get("join_mtp"),
            get("q8_sgemm"), get("bf_sgemm"),
            get("gdn_prep"), get("gdn_step_single"), get("gdn_step_prefill"), get("gdn_gate"),
            get("qsa_prepare_ring"), get("qsa_prepare_ring_vision"), get("qsa_score"), get("qsa_select"),
            get("attn_prep"), get("attn_prep_vision"), get("attn_step"),
            get("moe_router"), get("moe_router_sgemm"), get("moe_top8"), get("moe_top8_direct"), get("moe_sum"),
            get("mtp_gate_up_cached"), get("mtp_down_cached"), get("mtp_gate_up_masked"), get("mtp_down_masked"),
            {get("moe_gate_up"), get("moe_gate_up_q4"), get("moe_gate_up_iq2")},
            {get("moe_down"), get("moe_down_q4"), get("moe_down_iq2")},
            {get("moe_gate_up_v2"), get("moe_gate_up_q4_v2"), get("moe_gate_up_iq2_v2")},
            {get("moe_down_v2"), get("moe_down_q4_v2"), get("moe_down_iq2_v2")},
            {get("moe_group_gate_up"), get("moe_group_gate_up_q4"), get("moe_group_gate_up_iq2")},
            {get("moe_group_down"), get("moe_group_down_q4"), get("moe_group_down_iq2")},
            {get("moe_group_gate_up_v2"), get("moe_group_gate_up_q4_v2"), get("moe_group_gate_up_iq2_v2")},
            {get("moe_group_down_v2"), get("moe_group_down_q4_v2"), get("moe_group_down_iq2_v2")},
            {get("moe_span_gate_up"), get("moe_span_gate_up_q4"), get("moe_span_gate_up_iq2")},
            {get("moe_span_down"), get("moe_span_down_q4"), get("moe_span_down_iq2")},
            {get("moe_span_gate_up_v2"), get("moe_span_gate_up_q4_v2"), get("moe_span_gate_up_iq2_v2")},
            {get("moe_span_down_v2"), get("moe_span_down_q4_v2"), get("moe_span_down_iq2_v2")},
            get("moe_shared_gate_up_sgemm"), get("moe_shared_down_sgemm"),
            {}, {}
        };
        for(unsigned b=1;b<=MaxBatch;++b){
            auto s=std::to_string(b);
            fast.moe_shared_gate_up[b-1]=get(("moe_shared_gate_up_"+s).c_str());
            fast.moe_shared_down[b-1]=get(("moe_shared_down_"+s).c_str());
        }
    }
    Buffer alloc(size_t floats){
        auto buf=[dev newBufferWithLength:floats*4 options:MTLResourceStorageModeShared];
        if(!buf) throw ResourcePause("Metal needs more available memory. Try this message again later.");
        [buffers addObject:buf];
        return {buf};
    }
    id<MTLBuffer> allocTemp(size_t bytes){
        auto buf=[dev newBufferWithLength:bytes options:MTLResourceStorageModeShared];
        if(!buf) throw ResourcePause("Metal needs more available memory. Try this message again later.");
        return buf;
    }
    void start(){
        cmd=[queue commandBufferWithUnretainedReferences];
        enc=[cmd computeCommandEncoder];
        if(!enc) throw runtime_error("Metal command encoder unavailable");
    }
    id<MTLCommandBuffer> commitTracked(){
        if(!cmd) return nil;
        [enc endEncoding]; enc=nil;
        id<MTLCommandBuffer> submitted=cmd;
        [submitted commit];
        lastSubmitted=submitted;
        cmd=nil;
        return submitted;
    }
    void commit(){
        (void)commitTracked();
    }
    void drain(){
        if(cmd) commit();
        if(!lastSubmitted) return;
        [lastSubmitted waitUntilCompleted];
        auto status=lastSubmitted.status;
        auto err=lastSubmitted.error;
        lastSubmitted=nil;
        if(status!=MTLCommandBufferStatusCompleted) throw runtime_error(err.localizedDescription.UTF8String);
    }
    void finish(){
        commit();
        drain();
    }
    void run(const string &name, unsigned threads, unsigned x, std::initializer_list<Buffer> args,
             Pair p={}, unsigned y=1, unsigned z=1, bool hasParams=true, int paramSlot=-1) {
        [enc setComputePipelineState:pipeline.at(name)];
        int k=0;
        for(const Buffer &b:args) {
            if(k==paramSlot) k++;
            [enc setBuffer:b.buf offset:b.offset atIndex:k];
            k++;
        }
        if(hasParams) [enc setBytes:&p length:sizeof(p) atIndex:(paramSlot<0?k:paramSlot)];
        [enc dispatchThreadgroups:MTLSizeMake(x,y,z) threadsPerThreadgroup:MTLSizeMake(threads,1,1)];
    }
    void runPipeMasked(id<MTLComputePipelineState> p, unsigned threads, unsigned x,
                       std::initializer_list<Buffer> args, Quad mask, unsigned y=1, unsigned z=1) {
        [enc setComputePipelineState:p];
        int k=0;
        for(const Buffer &b:args) [enc setBuffer:b.buf offset:b.offset atIndex:k++];
        [enc setBytes:&mask length:sizeof(mask) atIndex:k];
        [enc dispatchThreadgroups:MTLSizeMake(x,y,z) threadsPerThreadgroup:MTLSizeMake(threads,1,1)];
    }
    void runPipe(id<MTLComputePipelineState> p, unsigned threads, unsigned x,
                 std::initializer_list<Buffer> args, Pair params={}, unsigned y=1, unsigned z=1,
                 bool hasParams=true, int paramSlot=-1) {
        [enc setComputePipelineState:p];
        int k=0;
        for(const Buffer &b:args) {
            if(k==paramSlot) k++;
            [enc setBuffer:b.buf offset:b.offset atIndex:k];
            k++;
        }
        if(hasParams) [enc setBytes:&params length:sizeof(params) atIndex:(paramSlot<0?k:paramSlot)];
        [enc dispatchThreadgroups:MTLSizeMake(x,y,z) threadsPerThreadgroup:MTLSizeMake(threads,1,1)];
    }
    void mv(Buffer w, Buffer x, Buffer y, unsigned batch, unsigned rows=0){
        unsigned n=rows?rows:w.rows;
        if(!batch || batch>8 || n%4 || w.width%256 || n>w.rows || (w.type!=8 && w.type!=30))
            throw runtime_error("Invalid projection shape");
        auto pipe=w.type==8?q8v2[batch-1]:bfv2[batch-1];
        if(pipe){
            // B==1 Q8: 1 row/sg (4/tg); B==1 BF: 4 rows/sg (16/tg); B==2..4: 2 rows/sg (8/tg); B>=5: 1 row/sg (4/tg).
            const unsigned perGroup=batch==1?(w.type==8?4u:16u):(batch<=4?8u:4u);
            runPipe(pipe,128,(n+perGroup-1)/perGroup,{w,x,y},{w.width,n});
            return;
        }
        run((w.type==8?"q8_":"bf_")+std::to_string(batch),128,n/4,{w,x,y},{w.width,n});
    }
    // Batched dense projection for prefill tiles (batch >= 16 uses 64x32 simdgroup_float8x8 SGEMM).
    void gemm(Buffer w, Buffer x, Buffer y, unsigned batch, unsigned rows=0){
        unsigned n=rows?rows:w.rows;
        if(!batch || n%4 || w.width%256 || n>w.rows || (w.type!=8 && w.type!=30))
            throw runtime_error("Invalid projection shape");
        auto pipe=w.type==8?fast.q8_sgemm:fast.bf_sgemm;
        if(batch>=16 && pipe){
            Quad shape={w.width,n,batch,0};
            runPipeMasked(pipe,128,(n+63)/64,{w,x,y},shape,(batch+31)/32,1);
            return;
        }
        for(unsigned t=0;t<batch;t+=MaxBatch){
            unsigned b=std::min(MaxBatch,batch-t);
            mv(w,x.add(size_t(t)*w.width*4),y.add(size_t(t)*n*4),b,n);
        }
    }
};

struct Weights {
    NSMutableArray *views=[NSMutableArray new];
    size_t boundBytes=0;
    const unsigned char *embedding=nullptr;
    // One token uses 2,176 bytes. Gather on CPU to avoid wiring the entire
    // 540 MB table into the GPU working set. Q8_0 scales and bytes are exact.
    void embed(const int *ids, unsigned n, Buffer res) const {
        float *dst=res.data();
        for(unsigned i=0;i<n;i++,dst+=8192) {
            if(unsigned(ids[i])>=Vocab) throw runtime_error("Token outside the model vocabulary");
            auto src=embedding+size_t(ids[i])*2176;
            for(unsigned j=0;j<64;j++,src+=34) {
                __fp16 scale;
                memcpy(&scale,src,2);
                for(unsigned k=0;k<32;k++) dst[j*32+k]=float(scale)*int8_t(src[2+k]);
            }
            for(int s=1;s<4;s++) memcpy(dst+s*2048,dst,2048*4);
        }
    }
    struct HCWeights { Buffer norm, down, up; };
    struct LayerWeights {
        HCWeights hcAttn, hcFfn, hcHead;
        Buffer attnQkvGate, ssmBetaAlpha, ssmConv1d, ssmA, ssmDtBias, ssmNorm, ssmOut;
        Buffer idxKProj, idxQProj, idxKNorm, idxQNorm;
        Buffer attnQ, attnK, attnV, attnQNorm, attnKNorm, attnOutput;
        Buffer pleKey, pleValue, pleNormQuery, pleNormKey, pleNormConv, pleConv1d;
        Buffer ffnGateInp, ffnGateInpSh;
        Buffer ffnGateSh, ffnUpSh, ffnDownSh;
        Buffer ffnGateExps, ffnUpExps, ffnDownExps;
        Buffer nextnHNorm, nextnENorm, nextnEHProj;
    };
    std::unordered_map<string,Buffer> params[41],output;
    LayerWeights lw[41];
    HCWeights outHc;
    Buffer outWeight;
    void resolve(){
        auto opt=[](const std::unordered_map<string,Buffer> &m,const char *k)->Buffer{
            auto it=m.find(k);
            return it==m.end()?Buffer{}:it->second;
        };
        auto hcOf=[&](const std::unordered_map<string,Buffer> &m,const string &pref,bool head=false)->HCWeights{
            return {opt(m,(pref+"norm.weight").c_str()),
                    opt(m,(pref+(head?"down.weight":"down_inject.weight")).c_str()),
                    opt(m,(pref+"up.weight").c_str())};
        };
        for(int l=0;l<41;++l){
            const auto &m=params[l];
            auto &w=lw[l];
            w.hcAttn=hcOf(m,"hc_attn_"); w.hcFfn=hcOf(m,"hc_ffn_"); w.hcHead=hcOf(m,"nextn.hc_head_",true);
            w.attnQkvGate=opt(m,"attn_qkv_gate.weight"); w.ssmBetaAlpha=opt(m,"ssm_beta_alpha.weight");
            w.ssmConv1d=opt(m,"ssm_conv1d.weight"); w.ssmA=opt(m,"ssm_a");
            w.ssmDtBias=opt(m,"ssm_dt.bias"); w.ssmNorm=opt(m,"ssm_norm.weight"); w.ssmOut=opt(m,"ssm_out.weight");
            w.idxKProj=opt(m,"indexer.k_proj.weight"); w.idxQProj=opt(m,"indexer.q_proj.weight");
            w.idxKNorm=opt(m,"indexer.k_norm.weight"); w.idxQNorm=opt(m,"indexer.q_norm.weight");
            w.attnQ=opt(m,"attn_q.weight"); w.attnK=opt(m,"attn_k.weight"); w.attnV=opt(m,"attn_v.weight");
            w.attnQNorm=opt(m,"attn_q_norm.weight"); w.attnKNorm=opt(m,"attn_k_norm.weight");
            w.attnOutput=opt(m,"attn_output.weight");
            w.pleKey=opt(m,"ple_key.weight"); w.pleValue=opt(m,"ple_value.weight");
            w.pleNormQuery=opt(m,"ple_norm_query.weight"); w.pleNormKey=opt(m,"ple_norm_key.weight");
            w.pleNormConv=opt(m,"ple_norm_conv.weight"); w.pleConv1d=opt(m,"ple_conv1d.weight");
            w.ffnGateInp=opt(m,"ffn_gate_inp.weight"); w.ffnGateInpSh=opt(m,"ffn_gate_inp_shexp.weight");
            w.ffnGateSh=opt(m,"ffn_gate_shexp.weight"); w.ffnUpSh=opt(m,"ffn_up_shexp.weight"); w.ffnDownSh=opt(m,"ffn_down_shexp.weight");
            w.ffnGateExps=opt(m,"ffn_gate_exps.weight"); w.ffnUpExps=opt(m,"ffn_up_exps.weight"); w.ffnDownExps=opt(m,"ffn_down_exps.weight");
            w.nextnHNorm=opt(m,"nextn.hnorm.weight"); w.nextnENorm=opt(m,"nextn.enorm.weight"); w.nextnEHProj=opt(m,"nextn.eh_proj.weight");
        }
        outHc=hcOf(output,"output_hc_",true);
        outWeight=opt(output,"output.weight");
    }
    template<size_t N>
    void load(Mapping &file,Device &gpu,const FileInfo &info,const TensorInfo (&spec)[N],
              const LoadProgress &progress={}) {
        file.openVerified(info);
        if(progress){
            // Engram owns its table. The draft layout skips two large
            // duplicate tensors before the first block.
            if(&info==&part2Info)
                file.preload({{spec[0].offset,Engram::start},{Engram::start+Engram::bytes,info.size}},progress);
            else file.preload({{spec[0].offset,info.size}},progress);
        }
        auto skip=[&](const char *key){
            return (!progress && strstr(key,"_exps.weight")) || !strcmp(key,"per_layer_token_embd.weight");
        };
        // Split at tensor boundaries in case a device limits a single MTLBuffer.
        const size_t page=getpagesize();
        size_t begin=0,end=0;
        id<MTLBuffer> current=nil;
        for(size_t i=0;i<N;i++) {
            const TensorInfo &t=spec[i];
            if(skip(t.key)) continue;
            if(!strcmp(t.key,"token_embd.weight")){
                embedding=(const unsigned char*)file.base+t.offset;
                continue;
            }
            size_t next=i+1<N?spec[i+1].offset:info.size;
            if(next>end) {
                begin=t.offset/page*page;
                end=std::min(begin+std::min<size_t>(gpu.dev.maxBufferLength,4ULL<<30),
                             (info.size+page-1)/page*page);
                // Never bind a streamed tensor or CPU embedding table to Metal.
                for(size_t j=i+1;j<N;j++){
                    if(skip(spec[j].key) || !strcmp(spec[j].key,"token_embd.weight") ||
                       (j+1<N?spec[j+1].offset:info.size)>end){
                        end=std::min(end,(spec[j].offset+page-1)/page*page);
                        break;
                    }
                }
                if(next>end) throw runtime_error("Metal buffer limit too small");
                current=[gpu.dev newBufferWithBytesNoCopy:(char*)file.base+begin length:end-begin
                                              options:MTLResourceStorageModeShared deallocator:nil];
                if(!current) throw ResourcePause("Metal could not load the mapped weights. Try this message again later.");
                if(!progress) madvise((char*)file.base+begin,end-begin,MADV_WILLNEED);
                [views addObject:current];
                boundBytes+=end-begin;
            }
            Buffer data={current,t.offset-begin,t.type,t.width,t.rows};
            string key=t.key;
            if(key.rfind("blk.",0)==0) {
                int layer=std::stoi(key.substr(4));
                params[layer][key.substr(key.find('.',4)+1)]=data;
            } else output[key]=data;
        }
    }
};
}
