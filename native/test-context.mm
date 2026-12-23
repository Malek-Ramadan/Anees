// Synthetic QSA selections only. No engine, GGUF files or model weights.
#include "runtime.h"
#include <numeric>
#include <random>

using namespace q4;

namespace {
constexpr unsigned maxTokens=32768, block=4, keep=512;
constexpr unsigned scoreStride=maxTokens/block, selectionStride=block*(keep+1);
constexpr unsigned guard=64, sentinel=0xdeadbeef;

// Sort the complete blocks stably so earlier blocks win ties. Attention
// consumes the winning blocks in sequence order, followed by the raw tail.
void reference(const float *scores,unsigned n,unsigned *dst){
    if(n<=2051) return; // Dense attention leaves the selection buffer alone.
    vector<unsigned> ids(n/block);
    std::iota(ids.begin(),ids.end(),0u);
    std::stable_sort(ids.begin(),ids.end(),[&](unsigned a,unsigned b){
        return scores[a]>scores[b];
    });
    ids.resize(keep);
    std::sort(ids.begin(),ids.end());
    for(auto id:ids) for(unsigned i=0;i<block;++i) *dst++=id*block+i;
    for(unsigned i=n-n%block;i<n;++i) *dst++=i;
}

void check(Device &gpu){
    auto scores=gpu.alloc(MaxBatch*scoreStride);
    const unsigned count=2*guard+MaxBatch*selectionStride;
    auto output=gpu.alloc(count);
    auto *actual=output.data<unsigned>();
    vector<unsigned> expected(count);
    std::mt19937 rng(42);
    unsigned rows=0;
    auto run=[&](unsigned pos,unsigned batch,const string &pattern){
        std::fill_n(actual,count,sentinel);
        std::fill(expected.begin(),expected.end(),sentinel);
        for(unsigned t=0;t<batch;++t){
            const unsigned n=pos+t+1;
            auto *s=scores.data()+scoreStride*t;
            // Poison invisible slots with scores higher than any visible one.
            std::fill_n(s,scoreStride,1e9f);
            for(unsigned i=0;i<n/block;++i){
                if(pattern=="equal") s[i]=0;
                else if(pattern=="ascending") s[i]=float(i);
                else s[i]=float(rng()%73)/11.f;
            }
            reference(s,n,expected.data()+guard+t*selectionStride);
        }
        gpu.start();
        gpu.run("qsa_select",256,batch,{scores,output.add(guard*sizeof(unsigned))},{pos,batch});
        gpu.finish();
        // Also check both guards, dense rows, unused rows and row padding.
        for(unsigned i=0;i<count;++i) if(actual[i]!=expected[i]){
            throw runtime_error(pattern+" at position "+std::to_string(pos)+
                ", output index "+std::to_string(int(i)-int(guard))+
                ": expected "+std::to_string(expected[i])+", got "+std::to_string(actual[i]));
        }
        rows+=batch;
    };
    for(auto pattern:{"equal","ascending","ties"}){
        run(2048,MaxBatch,pattern); // Dense to sparse, including all tail lengths.
        // Span grows by one for every 256 complete blocks, up to 32 bits.
        for(unsigned boundary=3072;boundary<maxTokens;boundary+=1024)
            run(boundary-4,MaxBatch,pattern);
        run(maxTokens-MaxBatch,MaxBatch,pattern);
        run(maxTokens-1,1,pattern);
    }
    std::cout<<"Passed "<<rows<<" QSA rows through "<<maxTokens
             <<" tokens, including ties, tails and guard checks.\n";
}
}

int main(){
    @autoreleasepool {
        try {
            Device gpu;
            check(gpu);
            return 0;
        } catch(const std::exception &e){
            std::cerr<<e.what()<<"\n";
            return 1;
        }
    }
}
