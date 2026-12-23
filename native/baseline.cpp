// Validation only. The native app itself never links this file or libllama.
#include <llama.h>
#include <algorithm>
#include <cmath>
#include <fstream>
#include <iostream>
#include <iomanip>
#include <vector>
#include <string>

int main(int argc, char **argv){
    bool small=argc==2 && std::string(argv[1])=="--batch8";
    llama_log_set([](enum ggml_log_level level,const char *text,void*){
        if(level==GGML_LOG_LEVEL_ERROR) std::cerr<<text;
    },nullptr);
    llama_backend_init();
    auto mp=llama_model_default_params();
    mp.n_gpu_layers=99;
    mp.load_mode=LLAMA_LOAD_MODE_MMAP;
    mp.lazy_mode=LLAMA_LAZY_MODE_ON;
    const char *files[]={"models/Qwen4-35B-A3B-experts-IQ3XXS-IQ3S-core.gguf","models/ple-iq4nl-from-ggml-org.gguf"};
    auto *model=llama_model_load_from_splits(files,2,mp);
    if(!model) return 1;
    auto cp=llama_context_default_params();
    cp.n_ctx=cp.n_batch=512;cp.n_ubatch=small?8:128;
    auto *ctx=llama_init_from_model(model,cp);
    if(!ctx) return 1;
    std::ifstream text("eval-text.txt");
    std::string input((std::istreambuf_iterator<char>(text)),{});
    std::vector<llama_token> tokens(input.size()+16);
    auto *vocab=llama_model_get_vocab(model);
    const int n=llama_vocab_n_tokens(vocab);
    if(llama_tokenize(vocab,input.data(),input.size(),tokens.data(),tokens.size(),true,false)<4096) return 2;
    std::ofstream out("build-native/ref.tmp");
    out<<std::setprecision(10);
    double total=0;
    auto batch=llama_batch_init(512,0,1);
    for(int i=0;i<8;i++){
        llama_memory_clear(llama_get_memory(ctx),true);
        batch.n_tokens=512;
        for(int j=0;j<512;j++){
            batch.token[j]=(j==0 && llama_vocab_get_add_bos(vocab))?llama_vocab_bos(vocab):tokens[i*512+j];
            batch.pos[j]=j;
            batch.n_seq_id[j]=1;
            batch.seq_id[j][0]=0;
            batch.logits[j]=true;
        }
        if(llama_decode(ctx,batch)) return 3;
        for(int j=0;j<511;j++){
            auto *p=llama_get_logits_ith(ctx,j);
            int best=std::max_element(p,p+n)-p;
            double z=0;
            for(int k=0;k<n;k++) z+=expf(p[k]-p[best]);
            double loss=log(z)+p[best]-p[batch.token[j+1]];
            if(!std::isfinite(loss)) return 4;
            if(j>=256) total+=loss;
            out<<batch.token[j]<<'\t'<<best<<'\t'<<loss<<'\n';
        }
        out<<batch.token[511]<<"\t-1\t0\n";
        std::cerr<<"Reference chunk "<<i+1<<" PPL "<<exp(total/((i+1)*255))<<"\n";
    }
    llama_batch_free(batch);
    llama_free(ctx);
    llama_model_free(model);
    llama_backend_free();
    return !out.good();
}
