// Synthetic by default. --model additionally exercises a fixed local sequence.
#include "chat.h"
using namespace q4;

static void require(bool ok,const char *why) {
    if(!ok) throw runtime_error(why);
}

static void testResume() {
    Engine e(4096,true);
    e.reserve(64);
    e.visuals.push_back({1,2,1,[NSMutableData dataWithLength:2*2048*sizeof(float)]});
    e.prepareVision(64);
    // A sub-page allocation may share a slab and ignore purge requests.
    auto unknown=e.gpu.alloc(16384);
    require(!e.restoreBuffers(),"Fresh engine requested replay");
    e.prevN=4;
    auto &g=e.cache[0];
    auto &a=e.cache[3];
    auto &draft=e.cache[40];
    for(auto b:{g.conv,g.state,a.k,a.v,a.raw,a.pool,draft.k,draft.v,draft.raw,draft.pool,e.pleHist,unknown})
        require(b.buf && !e.scratchOnly(b.buf),"Persistent or unclassified buffer treated as scratch");
    for(auto b:{e.logits,e.hidden,e.k,e.v,e.draftOut,e.draftHidden,e.shifted,e.pleVal,e.coordinates})
        require(b.buf && e.scratchOnly(b.buf),"Regenerated buffer required replay");

    auto lose=[&](Buffer target,bool replay) {
        e.rest();
        require(e.parked && !e.active,"Engine did not park");
        // Keep all other resources intact to isolate this loss under pressure.
        for(id<MTLBuffer> b in e.gpu.buffers)
            if(b!=target.buf) [b setPurgeableState:MTLPurgeableStateNonVolatile];
        [target.buf setPurgeableState:MTLPurgeableStateEmpty];
        require(e.restoreBuffers()==replay,replay?"Lost state missed replay":"Scratch loss triggered replay");
        require(!e.parked && !e.restoreBuffers(),"Repeated restore changed replay decision");
        for(id<MTLBuffer> b in e.gpu.buffers)
            require([b setPurgeableState:MTLPurgeableStateKeepCurrent]==MTLPurgeableStateNonVolatile,
                    "A buffer remained purgeable");
    };
    lose(e.logits,false);
    lose(e.coordinates,false);
    e.prepareVision(64);
    require(e.coordinates.data<unsigned>()[2*4+2]==2,"Visual coordinates were not rebuilt");
    for(unsigned bank:{0u,1u}){
        e.bank=bank;
        e.prevN=MaxBatch;
        lose(g.gdn[1-bank],false);
        lose(g.gdn[bank],true);
        e.prevN=1;
        lose(g.gdn[bank],false);
    }
    for(auto b:{g.conv,g.state,a.k,a.v,a.raw,a.pool,draft.k,e.pleHist,unknown}) lose(b,true);
}

static void testContinuation() {
    Engine e(4096,true);
    Tokenizer tokenizer(coreInfo.path);
    Options o;
    Session s(e,tokenizer,o);
    s.tokens=tokenizer.turn("Explain how lightning forms during a thunderstorm.",true,false);
    require(s.tokens.size()>12,"Test input too short");
    auto continueFromPrefix=[&](bool purge){
        s.pos=0;
        s.last.fill(0);
        e.forward(s.tokens,0,8,Engine::None);
        s.commit(8,false);
        e.forward(s.tokens,8,4,Engine::None);
        s.commit(2,false); // two speculative rows rejected
        if(purge){
            e.rest();
            for(id<MTLBuffer> b in e.gpu.buffers)
                if(e.scratchOnly(b)) [b setPurgeableState:MTLPurgeableStateEmpty];
            require(!e.resume(13),"Unexpected state loss during scratch eviction");
            // Tiny suballocations may ignore a purge. Overwrite all scratch
            // to prove no stale data survives in the continuation.
            for(id<MTLBuffer> b in e.gpu.buffers)
                if(e.scratchOnly(b)) memset(b.contents,0xff,b.length);
        }
        e.forward(s.tokens,10,2,Engine::All);
        s.commit(2,false);
        memcpy(e.shifted.data(),s.last.data(),s.last.size()*sizeof(float));
        e.draft(s.tokens.data()+12,e.shifted,12,1,o.shortlist);
        vector<float> out(e.logits.data(),e.logits.data()+2*Vocab);
        out.insert(out.end(),e.draftOut.data(),e.draftOut.data()+o.shortlist);
        return out;
    };
    auto ref=continueFromPrefix(false);
    auto resumed=continueFromPrefix(true);
    require(std::all_of(resumed.begin(),resumed.end(),[](float v){return std::isfinite(v);}),
            "Scratch data reached logits");
    require(!memcmp(ref.data(),resumed.data(),ref.size()*sizeof(float)),"Changed target or draft logits");
    std::cout<<"Passed scratch eviction and partial rollback with "<<ref.size()<<" bit-identical logits.\n";

    // Verify PrefixSnapshot produces bit-identical logits to a fresh full prefill.
    tokenizer.setSystemNote("You are a test desktop agent.");
    Options po=o; po.thinking=false; po.forbidThinking=true; po.greedy=true; po.keepWarm=true;
    Session ps(e,tokenizer,po);
    vector<int> dummyPrefix=tokenizer.encode("Screen:\nUI:\nbutton x=100 y=200: Save\nUser request:\n");
    unsigned offset=0;
    auto fullTokens=tokenizer.turn("Click Save",true,false,dummyPrefix,&offset);
    auto sysPrefix=tokenizer.turnSystemPrefix(false);
    require(!sysPrefix.empty() && fullTokens.size()>sysPrefix.size() &&
            memcmp(fullTokens.data(),sysPrefix.data(),sysPrefix.size()*sizeof(int))==0,
            "System prefix mismatch");
    ps.clear();
    e.resume(unsigned(fullTokens.size()));
    e.reserve(unsigned(fullTokens.size()));
    ps.tokens=fullTokens;
    while(ps.pos<fullTokens.size()){
        unsigned n=std::min(po.batch,unsigned(fullTokens.size())-ps.pos);
        e.forward(ps.tokens,ps.pos,n,ps.pos+n==fullTokens.size()?Engine::Last:Engine::None);
        ps.commit(n,false);
    }
    vector<float> refLogits(e.logits.data(),e.logits.data()+Vocab);

    Session::PrefixSnapshot snap;
    require(ps.buildPrefixSnapshot(sysPrefix,snap),"Failed to build prefix snapshot");
    // Overwrite live KV/GDN/PLE state before restoring from snapshot.
    ps.clear();
    require(ps.restorePrefixSnapshot(snap),"Failed to restore prefix snapshot");
    ps.tokens.insert(ps.tokens.end(),fullTokens.begin()+sysPrefix.size(),fullTokens.end());
    while(ps.pos<fullTokens.size()){
        unsigned n=std::min(po.batch,unsigned(fullTokens.size())-ps.pos);
        e.forward(ps.tokens,ps.pos,n,ps.pos+n==fullTokens.size()?Engine::Last:Engine::None);
        ps.commit(n,false);
    }
    vector<float> snapLogits(e.logits.data(),e.logits.data()+Vocab);
    require(!memcmp(refLogits.data(),snapLogits.data(),Vocab*sizeof(float)),
            "PrefixSnapshot logits differed from fresh prefill");
    std::cout<<"Passed PrefixSnapshot restore with "<<Vocab<<" bit-identical logits.\n";
}

int main(int argc,char **argv){
    @autoreleasepool {
        try {
            testResume();
            std::cout<<"Passed scratch, visual coordinates, recurrent state, KV and unknown buffer loss.\n";
            if(argc==2 && string(argv[1])=="--model") testContinuation();
            return 0;
        } catch(const std::exception &e){
            std::cerr<<e.what()<<"\n";
            return 1;
        }
    }
}
