// Compare the original two checkpoints with a single checkpoint and replay.
// Synthetic Metal inputs only. No model data or chat history is needed.
#include "runtime.h"
#include <random>
using namespace q4;

static void test(Device &gpu){
    constexpr unsigned cells=32*128*128, width=8256, channels=4096;
    Buffer inputs[]={gpu.alloc(MaxBatch*width),gpu.alloc(MaxBatch*width)};
    auto full=gpu.alloc(2*cells), single=gpu.alloc(cells);
    auto original=gpu.alloc(MaxBatch*channels), replayed=gpu.alloc(MaxBatch*channels);
    std::mt19937 rng(87);
    unsigned bank=0, previous=0, batches=0;
    auto step=[&](unsigned n,unsigned accepted){
        @autoreleasepool {
            bank=1-bank;
            auto in=inputs[bank], prior=inputs[1-bank];
            for(unsigned i=0;i<n;++i){
                float *row=in.data()+i*width;
                for(unsigned j=0;j<8192;++j) row[j]=(int(rng()%2049)-1024)/8192.f;
                for(unsigned j=0;j<32;++j){
                    row[8192+j]=.25f+(rng()%128)/256.f;
                    row[8224+j]=.96f+(rng()%32)/1024.f;
                }
            }
            const unsigned resume=accepted?1+accepted:0;
            const unsigned legacy=accepted && accepted==previous?1:resume;
            gpu.start();
            gpu.run("gdn_step",128,1024,{in,full,original,prior},{legacy,n},1,1,true,3);
            gpu.run("gdn_step_single",128,1024,{in,single,replayed,prior},{resume,n},1,1,true,3);
            gpu.finish();
            if(memcmp(original.data(),replayed.data(),n*channels*sizeof(float)) ||
               memcmp(full.data()+(n>1?cells:0),single.data(),cells*sizeof(float)))
                throw runtime_error("GDN mismatch at batch "+std::to_string(batches)+
                                    " accepting "+std::to_string(accepted)+" of "+std::to_string(previous));
            previous=n;
            ++batches;
        }
    };
    for(unsigned n=1;n<=MaxBatch;++n){
        step(n,0);
        for(unsigned accepted=1;accepted<=n;++accepted) step(n,accepted);
    }
    for(unsigned i=0;i<256;++i) step(1+rng()%MaxBatch,1+rng()%previous);
    std::cout<<"PASS "<<batches<<" GDN batches with bit-identical first checkpoints and outputs.\n";
}

int main(){
    @autoreleasepool {
        try{Device gpu; test(gpu);return 0;}
        catch(const std::exception &e){std::cerr<<e.what()<<"\n";return 1;}
    }
}
