// Synthetic Metal parity check. No ExpertCache instance, model files or chat.
#include "experts.h"
using namespace q4;

namespace {
using C=ExpertCache;
constexpr unsigned guard=64, slots=64, ranks=9;
static_assert(slots==C::uniqueMax && HotBudget::full==16 && C::baseBanks==5 && C::banks==10 && C::maxHot==128 && MaxBatch==8);

// A different payload for each matrix and block, with positive finite FP16
// scales. All remaining bits are legal IQ3 codebook indices/signs or Q8 bytes.
uint32_t randomWord(){
    static uint32_t x=0x736c6f74;
    x^=x<<13; x^=x>>17; x^=x<<5;
    return x;
}
Buffer weights(Device &gpu,unsigned blocks,unsigned stride){
    auto b=gpu.alloc(size_t(blocks)*stride/4);
    auto p=b.data<unsigned char>();
    for(unsigned i=0;i<blocks;++i,p+=stride){
        __fp16 scale=(1+(randomWord()&3))/16384.f;
        memcpy(p,&scale,2);
        for(unsigned j=2;j<stride;j+=4){
            auto bits=randomWord();
            memcpy(p+j,&bits,4);
        }
    }
    return b;
}

struct Output {
    unsigned width;
    Buffer storage;
    Output(Device &gpu,unsigned w):width(w),storage(gpu.alloc(MaxBatch*ranks*w+2*guard)){}
    Buffer data() const {return storage.add(guard*sizeof(float));}
    void poison() const {memset(storage.data(),0xff,storage.buf.length);}
    void check(const Output &other,unsigned batch,const string &label) const {
        const unsigned count=batch*ranks*width;
        for(const Output *o:{this,&other}){
            auto bits=o->storage.data<uint32_t>();
            for(unsigned i=0;i<MaxBatch*ranks*width+2*guard;++i)
                if((i<guard || i>=guard+count) && bits[i]!=UINT32_MAX)
                    throw runtime_error(label+" output guard changed");
        }
        auto a=data().data<float>(),b=other.data().data<float>();
        if(memcmp(a,b,count*sizeof(float))) throw runtime_error(label+" bit mismatch");
        for(unsigned r=0;r<batch*ranks;++r){
            bool nonzero=false;
            for(unsigned j=0;j<width;++j){
                float v=a[r*width+j];
                if(!std::isfinite(v)) throw runtime_error(label+" missing or non-finite result");
                if(v!=0) nonzero=true;
            }
            if(!nonzero) throw runtime_error(label+" empty output row");
        }
    }
};

void test(Device &gpu){
    constexpr ExpertFormat fmt(Quant::IQ3);
    auto gates=weights(gpu,slots*4096,98),ups=weights(gpu,slots*4096,98),downs=weights(gpu,slots*4096,110);
    auto sg=weights(gpu,32768,34),su=weights(gpu,32768,34),sd=weights(gpu,32768,34);
    auto page=gpu.alloc(16*fmt.perExpert/4);
    auto x=gpu.alloc(MaxBatch*2048),flatIDs=gpu.alloc(slots),pagedIDs=gpu.alloc(slots);
    for(unsigned i=0;i<MaxBatch*2048;++i) x.data()[i]=(int(randomWord()%257)-128)/256.f;
    Output mid(gpu,512),pagedMid(gpu,512),out(gpu,2048),pagedOut(gpu,2048);
    for(unsigned quota:{0,4,8,11,12,16}){
        // Reference slots 16..31 are not routed as scratch. Reverse them in
        // the page so accidentally using the low bits of a paged ID fails.
        auto bank=[&](unsigned b){
            return quota>=C::limits[b+1]?page.add(C::limits[b]*fmt.perExpert):gates;
        };
        memset(page.data(),0xff,page.buf.length);
        for(unsigned p=0;p<3;++p){
            auto src=p==0?gates:p==1?ups:downs;
            size_t stride=p==2?fmt.downBytes:fmt.gateBytes;
            for(unsigned j=0;j<quota;++j)
                memcpy(page.data<unsigned char>()+j*fmt.perExpert+p*fmt.gateBytes,
                       src.data<unsigned char>()+(31-j)*stride,stride);
        }
        for(unsigned batch=1;batch<=MaxBatch;++batch) @autoreleasepool {
            for(unsigned t=0;t<batch;++t){
                unsigned ids[]={0,63,39,40,3+t,62-t,32+t%7,41+t};
                if(quota){
                    ids[4]=64; ids[5]=64+quota-1;
                    ids[6]=65+(2*t)%(quota-2);
                    ids[7]=65+(2*t+1)%(quota-2);
                }
                for(unsigned j=0;j<8;++j){
                    unsigned slot=ids[(j+t+batch)%8];
                    pagedIDs.data<unsigned>()[t*8+j]=slot;
                    flatIDs.data<unsigned>()[t*8+j]=slot<64?slot:31-(slot-64);
                }
            }
            mid.poison(); pagedMid.poison(); out.poison(); pagedOut.poison();
            gpu.start();
            gpu.run("moe_gate_up",64,128,{x,flatIDs,gates,ups,sg,su,mid.data()},{},9,batch,false);
            gpu.run("moe_gate_up_paged",64,128,{x,pagedIDs,gates,ups,sg,su,pagedMid.data(),
                    bank(0),bank(1),bank(2),bank(3),bank(4)},{},9,batch,false);
            gpu.run("moe_down",64,256,{mid.data(),flatIDs,downs,sd,out.data()},{},9,batch,false);
            gpu.run("moe_down_paged",64,256,{pagedMid.data(),pagedIDs,downs,sd,pagedOut.data(),
                    bank(0),bank(1),bank(2),bank(3),bank(4)},{},9,batch,false);
            gpu.finish();
            string suffix=" quota="+std::to_string(quota)+" batch="+std::to_string(batch);
            mid.check(pagedMid,batch,"gate/up"+suffix);
            out.check(pagedOut,batch,"down"+suffix);
        }
    }
    // Verify 10-bank masked _v2 kernels with split hit+shared and miss passes across extended slots (0..127).
    auto extPage=gpu.alloc(C::maxHot*fmt.perExpert/4);
    for(unsigned p=0;p<3;++p){
        auto src=p==0?gates:p==1?ups:downs;
        size_t stride=p==2?fmt.downBytes:fmt.gateBytes;
        for(unsigned j=0;j<C::maxHot;++j)
            memcpy(extPage.data<unsigned char>()+j*fmt.perExpert+p*fmt.gateBytes,
                   src.data<unsigned char>()+(j%64)*stride,stride);
    }
    auto extBank=[&](unsigned b){
        return extPage.add(C::limits[b]*fmt.perExpert);
    };
    for(unsigned batch:{1u,3u,8u}) @autoreleasepool {
        uint64_t hitBits=0,missBits=0;
        for(unsigned t=0;t<batch;++t){
            unsigned slotsRow[8]={0, 64+0, 64+15, 64+16, 64+32, 64+48, 64+64, 64+127};
            for(unsigned j=0;j<8;++j){
                unsigned slot=slotsRow[(j+t)%8];
                pagedIDs.data<unsigned>()[t*8+j]=slot;
                flatIDs.data<unsigned>()[t*8+j]=slot<64?slot:(slot-64)%64;
                if((t+j)&1) missBits|=1ULL<<(t*8+j);
                else hitBits|=1ULL<<(t*8+j);
            }
        }
        Quad hitMask={uint32_t(hitBits),uint32_t(hitBits>>32),1u,0u};
        Quad missMask={uint32_t(missBits),uint32_t(missBits>>32),0u,0u};
        mid.poison(); pagedMid.poison(); out.poison(); pagedOut.poison();
        gpu.start();
        gpu.run("moe_gate_up",64,128,{x,flatIDs,gates,ups,sg,su,mid.data()},{},9,batch,false);
        gpu.run("moe_down",64,256,{mid.data(),flatIDs,downs,sd,out.data()},{},9,batch,false);
        auto gPipe=gpu.pipeline.at("moe_gate_up_v2"), dPipe=gpu.pipeline.at("moe_down_v2");
        gpu.runPipeMasked(gPipe,64,128,{x,pagedIDs,gates,ups,sg,su,pagedMid.data(),
                extBank(0),extBank(1),extBank(2),extBank(3),extBank(4),
                extBank(5),extBank(6),extBank(7),extBank(8),extBank(9)},hitMask,9,batch);
        gpu.runPipeMasked(dPipe,64,256,{pagedMid.data(),pagedIDs,downs,sd,pagedOut.data(),
                extBank(0),extBank(1),extBank(2),extBank(3),extBank(4),
                extBank(5),extBank(6),extBank(7),extBank(8),extBank(9)},hitMask,9,batch);
        gpu.runPipeMasked(gPipe,64,128,{x,pagedIDs,gates,ups,sg,su,pagedMid.data(),
                extBank(0),extBank(1),extBank(2),extBank(3),extBank(4),
                extBank(5),extBank(6),extBank(7),extBank(8),extBank(9)},missMask,9,batch);
        gpu.runPipeMasked(dPipe,64,256,{pagedMid.data(),pagedIDs,downs,sd,pagedOut.data(),
                extBank(0),extBank(1),extBank(2),extBank(3),extBank(4),
                extBank(5),extBank(6),extBank(7),extBank(8),extBank(9)},missMask,9,batch);
        gpu.finish();
        string suffix=" v2-masked batch="+std::to_string(batch);
        mid.check(pagedMid,batch,"gate/up"+suffix);
        out.check(pagedOut,batch,"down"+suffix);
    }
}
}

int main(){
    @autoreleasepool {
        try {
            Device gpu;
            test(gpu);
            std::cout<<"48 paged MoE cases matched the original gate/up and down kernels bit for bit.\n";
            return 0;
        } catch(const std::exception &e){
            std::cerr<<e.what()<<"\n";
            return 1;
        }
    }
}
