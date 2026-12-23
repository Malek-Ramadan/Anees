// Standalone deterministic Metal comparisons. No model files needed.
#include "engine.h"
#include <random>
using namespace q4;
namespace {
constexpr unsigned cap=32768, stride=128, guard=128, ring=Engine::rawRows;
constexpr unsigned storage=(ring+MaxBatch-1)*stride;
constexpr unsigned marker=0xDEADBEEF;
static_assert(ring==32 && MaxBatch==8);

void testGrowth(){
    Engine e(4096,true);
    auto fixed=e.gpu.buffers.count;
    unsigned previous=0;
    for(unsigned end:{1,512,513,2048,2049,4096}){
        const unsigned expected=end<=512?512:end<=2048?2048:4096;
        e.reserve(end);
        if(e.allocated!=expected || e.gpu.buffers.count!=fixed+11*4)
            throw runtime_error("Unexpected KV allocation");
        for(unsigned layer=0;layer<=40;++layer) if(layer%4==3 || layer==40){
            auto &c=e.cache[layer];
            unsigned tag=marker+layer*4;
            auto check=[&](Buffer data,unsigned before,unsigned after){
                auto words=data.data<unsigned>();
                if(data.buf.length!=sizeof(unsigned)*after ||
                   (before && (words[0]!=tag || words[before-1]!=~tag)))
                    throw runtime_error("Lost KV data during growth");
                words[0]=tag;
                words[after-1]=~tag;
                ++tag;
            };
            check(c.k,previous*256,expected*256);
            check(c.v,previous*256,expected*256);
            check(c.pool,previous*16,expected*16);
            check(c.raw,previous?storage:0,storage);
        }
        previous=expected;
    }
    e.clearKV();
    if(e.allocated || e.gpu.buffers.count!=fixed) throw runtime_error("Leaked KV buffers");
    std::cout<<"PASS KV growth at 512 and 2048, including the draft layer and release.\n";
}

void test(Device &gpu){
    auto weights=gpu.alloc(2048*128/2);
    weights.type=30; weights.width=2048; weights.rows=128;
    auto x=gpu.alloc(MaxBatch*2048), coords=gpu.alloc(4*cap);
    auto normK=gpu.alloc(stride),normQ=gpu.alloc(stride);
    auto raw=gpu.alloc(cap*stride),mem=gpu.alloc(storage+2*guard), small=mem.add(guard*4);
    auto pool=gpu.alloc(cap/4*64), compact=gpu.alloc(cap/4*64);
    auto q=gpu.alloc(512*MaxBatch), q2=gpu.alloc(512*MaxBatch);

    std::mt19937 rng(578);
    auto value=[&]{return (int(rng()%2001)-1000)/1024.f;};
    for(unsigned i=0;i<2048*128;++i){
        float f=value();
        unsigned v;
        memcpy(&v,&f,4);
        weights.data<uint16_t>()[i]=uint16_t(v>>16);
    }
    for(unsigned i=0;i<stride;++i){normK.data()[i]=value();normQ.data()[i]=value();}
    for(unsigned i=0;i<cap;++i){
        auto v=coords.data<unsigned>()+4*i;
        v[0]=i/36*6;v[1]=v[0]+(i/6)%6;v[2]=v[0]+i%6;v[3]=marker;
    }
    unsigned calls=0,wrapped=0,rollback=0,rows=0;
    for(bool vision:{false,true}){
        auto phase=[&](unsigned start,unsigned end,unsigned mode){
            unsigned pos=start;
            std::fill_n(mem.data<unsigned>(),storage+2*guard,marker);
            for(Buffer b:{pool,compact}) std::fill_n(b.data<unsigned>(),cap/4*64,marker);
            while(pos<end) @autoreleasepool {
                unsigned n=mode==0?1+(pos/32)%8:1+rng()%8;
                n=std::min(n,end-pos);
                const unsigned accept=mode==0?1:mode==1?n:1+rng()%n;
                for(unsigned i=0;i<n*2048;++i) x.data()[i]=value();
                for(unsigned i=0;i<MaxBatch*512;++i) q.data()[i]=value();
                memcpy(q2.data(),q.data(),q.buf.length);
                gpu.start();
                gpu.mv(weights,x,raw.add(pos*stride*4),n);
                gpu.mv(weights,x,small.add((pos%ring)*stride*4),n);
                auto run=[&](string name,Buffer k,Buffer query,Buffer pools){
                    if(vision) gpu.run(name+"_vision",160,n,{k,query,normK,normQ,pools,coords},{pos,n},1,1,true,5);
                    else gpu.run(name,160,n,{k,query,normK,normQ,pools},{pos,n});
                };
                run("qsa_prepare",raw,q,pool);
                run("qsa_prepare_ring",small,q2,compact);
                gpu.finish();
                auto require=[&](bool ok,const char *region){
                    if(!ok) throw runtime_error(string(region)+" mismatch at "+std::to_string(pos)+
                          " batch "+std::to_string(n)+" vision "+std::to_string(vision));
                };
                for(unsigned i=0;i<guard;++i) require(mem.data<unsigned>()[i]==marker &&
                    mem.data<unsigned>()[storage+guard+i]==marker,"ring guard");
                for(unsigned i=std::max(start,pos>8?pos-8:0);i<pos+n;++i)
                    require(!memcmp(small.data()+(i%ring)*stride,raw.data()+i*stride,4*stride),"raw");
                require(!memcmp(q.data(),q2.data(),q.buf.length),"queries");
                require(!memcmp(pool.data(),compact.data(),pool.buf.length),"pooled keys");
                ++calls; rows+=n;
                wrapped+=pos%ring+n>ring;
                rollback+=accept<n;
                pos+=accept;
            }
        };
        // Accept only the first row to exhaust every (residue, B) pair.
        phase(0,256,0);
        phase(1920,2432,0); // split dense and sparse query paths
        phase(3072,3520,1);
        phase(32000,cap,2); // partial speculative acceptance and 32K edge
        phase(cap-256,cap,0);
    }
    std::cout<<"PASS "<<calls<<" batches, "<<rows<<" rows, "<<wrapped<<" wraps, "<<rollback
             <<" partial accepts. Text and vision, old and ring, bit-exact raw, query, pooled and guard checks.\n";
}
}
int main(){
    @autoreleasepool {
        try{testGrowth();Device gpu;test(gpu);return 0;}
        catch(const std::exception &e){std::cerr<<e.what()<<"\n";return 1;}
    }
}
