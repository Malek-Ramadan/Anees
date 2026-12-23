#pragma once
#include "engine.h"
#include <filesystem>
#include <fstream>
#include <chrono>
namespace q4 {
inline double now() {
    return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
inline int best(const float *v) {
    return int(std::max_element(v,v+Vocab)-v);
}
inline double loss(const float *v,int next,int top){
    float peak=v[top];
    double z=0;
    for(unsigned i=0;i<Vocab;i++) z+=expf(v[i]-peak);
    return double(peak)-v[next]+log(z);
}
inline void evaluate(Engine &e,unsigned chunks,unsigned batch){
    std::ifstream ref("build-native/reference.tsv");
    vector<int> tokens(512),top(512);
    std::filesystem::path directory="build-native";
    if(e.config.quant==Quant::Q4) directory/="q4";
    if(e.config.quant==Quant::IQ2) directory/="iq2";
    std::filesystem::create_directories(directory);
    vector<double> nll(512);
    std::ofstream report(directory/"native.tsv");
    if(!report) throw runtime_error("Cannot open the evaluation report for this quantization.");
    double nativeLoss=0,refLoss=0,err=0;
    int scored=0,agree=0,all=0;
    double begin=now();
    for(unsigned c=0;c<chunks;c++){
        for(unsigned t=0;t<512;t++) {
            if(!(ref>>tokens[t]>>top[t]>>nll[t]) || unsigned(tokens[t])>=Vocab)
                throw runtime_error("Invalid or missing build-native/reference.tsv");
        }
        for(unsigned pos=0;pos<512;pos+=batch) {
            unsigned n=std::min(512-pos,batch);
            e.forward(tokens,pos,n,Engine::All);
            for(unsigned j=0;j<n && pos+j<511;j++){
                auto v=e.logits.data()+j*Vocab;
                int t=pos+j;
                int arg=best(v);
                double l=loss(v,tokens[t+1],arg);
                if(!std::isfinite(l)) throw runtime_error("Non-finite logits");
                report<<tokens[t]<<'\t'<<arg<<'\t'<<l<<'\n';
                if(!c && t<5) std::cerr<<"pos "<<t<<" top "<<arg<<" ref "<<top[t]<<" loss "<<l<<" ref "<<nll[t]<<"\n";
                if(arg==top[t]) ++agree;
                ++all;
                err+=std::abs(l-nll[t]);
                if(t>=256){nativeLoss+=l; refLoss+=nll[t]; scored++;}
            }
        }
        report<<tokens[511]<<"\t-1\t0\n";
        std::cerr<<"chunks "<<c+1<<" native PPL "<<exp(nativeLoss/scored)<<" reference "<<exp(refLoss/scored)
                 <<" top1 "<<agree<<"/"<<all<<" mean abs NLL delta "<<err/all<<" time "<<now()-begin<<" s\n";
    }
}
}
