// From the project root after building either app, for example:
// clang++ -std=c++17 -O2 -Wall -Wextra -fobjc-arc -Ibuild-native/q4 -framework Metal -framework Foundation native/test-loading.mm -o /tmp/test-loading
// /tmp/test-loading
// Uses the generated layout constants and shaders, but no model files.
#include "runtime.h"
using namespace q4;

namespace {
void require(bool ok,const char *reason){if(!ok) throw runtime_error(reason);}

void configurations(){
    require(ModelConfig{}.quant==defaultQuant && ModelConfig{}.streamed(),"Build default changed");
    for(auto q:{Quant::IQ2,Quant::IQ3,Quant::Q4}){
        const bool q4=q==Quant::Q4,iq2=q==Quant::IQ2;
        require(&tokenizerFile(q)==(q4?&q4Info:iq2?&iq2Info:&iq3Info),"Wrong tokenizer");
        const ModelConfig hybrid{q,LoadMode::Hybrid};
        require(hybrid.fits(0) && hybrid.preloadBytes()==0,"Hybrid requires preload");
        bool available=true;
        try {hybrid.requireLayout();} catch(const runtime_error &){available=false;}
        require(available==(q4?hasQ4Layout:iq2?hasIQ2Layout:hasIQ3Layout),"Incorrect layout availability");
        // Expected byte counts for the validated core, Engram and nonduplicate
        // draft tensors. The header and two draft copies are never resident.
        for(auto mode:{LoadMode::Core,LoadMode::Full}) for(bool draft:{false,true}){
            const ModelConfig config{q,mode};
            size_t bytes=q4?21366575616ULL:iq2?13565170176ULL:16081752576ULL;
            if(mode==LoadMode::Full) bytes+=11520258048ULL;
            if(draft) bytes+=915168256;
            require(!config.streamed() && config.preloadBytes(draft)==bytes,"Wrong preload budget");
            const auto threshold=bytes+(4ULL<<30);
            require(config.fits(threshold,draft) && !config.fits(threshold-1,draft),"Wrong RAM threshold");
        }
    }
}

struct Fixture {
    char path[64]="/tmp/anees-loading.XXXXXX";
    int fd=mkstemp(path);
    Fixture(){require(fd>=0,"Cannot create synthetic model");}
    ~Fixture(){close(fd);unlink(path);}
    void save(const vector<unsigned char> &data){
        require(write(fd,data.data(),data.size())==ssize_t(data.size()),"Cannot write synthetic model");
    }
};

void mapping(){
    Fixture file;
    const size_t page=getpagesize(),size=5*page;
    file.save(vector<unsigned char>(size,73));
    {
        Mapping map;
        map.openFile(file.path,size);
        size_t copied=0;
        map.preload({{32,page},{3*page+64,size}},[&](size_t n){copied+=n;});
        require(map.fd==-1 && copied==3*page-96,"Unexpected copied bytes or retained descriptor");
        require(pwrite(file.fd,"X",1,32)==1,"Cannot change fixture");
        auto p=(const unsigned char *)map.base;
        for(size_t i=0;i<size;++i)
            require(p[i]==((i>=32 && i<page) || i>=3*page+64?73:0),"Preload copied a hole or retained file backing");
    }
    struct Cancelled {};
    bool cancelled=false;
    try {
        Mapping map;
        map.openFile(file.path,size);
        map.preload({{0,page},{page,size}},[&](size_t n){
            require(n==page,"Preload continued after cancellation");
            throw Cancelled{};
        });
    }catch(const Cancelled &){cancelled=true;}
    require(cancelled,"Cancellation was ignored");
    Mapping map;
    map.openFile(file.path,size);
    require(ftruncate(file.fd,page)==0,"Cannot truncate fixture");
    bool failed=false;
    size_t copied=0;
    try {map.preload({{0,size}},[&](size_t n){copied+=n;});}
    catch(const runtime_error &){failed=true;}
    require(failed && copied==page,"Truncated model accepted or progress counted unread bytes");
}

void routing(Device &gpu){
    auto logits=gpu.alloc(257),ids=gpu.alloc(8),weights=gpu.alloc(9),error=gpu.alloc(1);
    for(unsigned i=0;i<=256;i++) logits.data()[i]=float(i);
    *error.data<unsigned>()=0;
    auto run=[&]{
        gpu.start();
        gpu.run("moe_top8_direct",32,1,{logits,ids,weights,error});
        gpu.finish();
        for(unsigned j=0;j<8;++j) require(ids.data<unsigned>()[j]<256,"Out-of-bounds expert");
    };
    run();
    require(ids.data<unsigned>()[0]==255 && !*error.data<unsigned>(),"Valid route rejected");
    logits.data()[255]=INFINITY;
    run();
    require(*error.data<unsigned>()==1,"Invalid route accepted");
    logits.data()[255]=255;
    run();
    require(*error.data<unsigned>()==1,"Next layer erased the router error");
}

void weights(Device &gpu,Quant quant){
    const bool q4=quant==Quant::Q4,iq2=quant==Quant::IQ2;
    // Two routed experts in the target format, plus a Q8 shared expert,
    // two token embeddings and a small dense projection. Use non-page offsets.
    const unsigned stride=q4?144:iq2?98:110;
    const size_t header=32,shared=header+2*4096*stride,emb=shared+32768*34,output=emb+128*34;
    const TensorInfo spec[]={
        {"blk.0.ffn_down_exps.weight",header,q4?12u:iq2?18u:21u,512,2048},
        {"blk.0.ffn_down_shexp.weight",shared,8,512,2048},
        {"token_embd.weight",emb,8,2048,2},
        {"output.weight",output,8,256,4}
    };
    vector<unsigned char> data(output+32*34);
    memcpy(data.data(),"GGUF",4);
    for(unsigned i=0;i<2*4096;i++){
        auto p=data.data()+header+i*stride;
        __fp16 d=1+i/4096;
        memcpy(p,&d,2);
        // IQ3_XXS and IQ3_S zero indices select unit weights. For Q4_K set every
        // subscale and both nibbles to one, leaving the minimum zero.
        if(q4){memset(p+4,1,4);memset(p+12,1,4);memset(p+16,0x11,128);}
    }
    auto q8=[&](size_t start,size_t count,int value){
        __fp16 d=1;
        for(size_t i=0;i<count;++i){
            auto p=data.data()+start+34*i;
            memcpy(p,&d,2);
            memset(p+2,value,32);
        }
    };
    q8(shared,32768,4);
    q8(emb+64*34,64,3);
    q8(output,32,-2);
    Fixture file;
    file.save(data);
    unsigned char hash[32];
    char hex[65];
    CC_SHA256(data.data(),header,hash);
    for(int i=0;i<32;i++) snprintf(hex+i*2,3,"%02x",hash[i]);
    const q4::FileInfo info={file.path,data.size(),header,hex};

    for(bool preload:{false,true}) @autoreleasepool {
        Mapping map;
        Weights model;
        size_t copied=0;
        LoadProgress progress;
        if(preload) progress=[&](size_t n){copied+=n;};
        model.load(map,gpu,info,spec,progress);
        auto &params=model.params[0];
        require(copied==(preload?data.size()-header:0),"Wrong weight preload range");
        require(params.count("ffn_down_exps.weight")==preload,"Incorrect expert binding");
        require(!model.output.count("token_embd.weight"),"CPU embedding bound to Metal");
        const int token=1;
        auto x=gpu.alloc(8192),y=gpu.alloc(4),ids=gpu.alloc(8),result=gpu.alloc(9*2048);
        model.embed(&token,1,x);
        for(unsigned i=0;i<8192;++i) require(x.data()[i]==3,"Wrong embedding");
        for(unsigned i=0;i<8;++i) ids.data<unsigned>()[i]=i%2;
        gpu.start();
        gpu.mv(model.output.at("output.weight"),x,y,1);
        if(preload)
            gpu.run(q4?"moe_down_q4":iq2?"moe_down_iq2":"moe_down",64,256,
                {x,ids,params.at("ffn_down_exps.weight"),params.at("ffn_down_shexp.weight"),result},{},9,1,false);
        gpu.finish();
        for(unsigned i=0;i<4;++i) require(y.data()[i]==-2*3*256,"Dense projection failed");
        if(preload) for(unsigned i=0;i<9*2048;++i){
            unsigned rank=i/2048;
            require(result.data()[i]==3*512*(rank==8?4:1+rank%2),"Direct expert projection failed");
        }
    }
}
}

int main(){
    @autoreleasepool {
        try {
            configurations();
            mapping();
            Device gpu;
            routing(gpu);
            for(auto q:{Quant::IQ2,Quant::IQ3,Quant::Q4}) weights(gpu,q);
            std::cout<<"PASS loading budgets, sparse preload, cancellation, short reads, IQ2, IQ3 and Q4_K_M Metal projections.\n";
            return 0;
        }catch(const std::exception &e){std::cerr<<e.what()<<"\n";return 1;}
    }
}
