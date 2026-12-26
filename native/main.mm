#include "openai-server.h"
#include <sstream>
using namespace q4;

static int app(int argc,char **argv) {
    Options o;
    ModelConfig config;
    o.seed=std::random_device{}();
    unsigned eval=0;
    string input;
    bool once=false,finalOnly=false,serve=false;
    openai::ServerConfig serverCfg;
    string apiKeyPath;
    for(int i=1;i<argc;i++){
        string a=argv[i];
        auto arg=[&]() -> string {
            if(++i>=argc) throw runtime_error("Expected a value after "+a);
            return argv[i];
        };
        auto num=[&](unsigned min,unsigned max) {
            string value=arg();size_t end=0;
            auto n=std::stoul(value,&end);
            if(end!=value.size() || n<min || n>max) throw runtime_error("Invalid value for "+a);
            return unsigned(n);
        };
        if(a=="--check"){
            Device d;
            std::cerr<<d.dev.name.UTF8String<<" "<<d.pipeline.size()<<" Metal kernels\n";
            return 0;
        } else if(a=="--help" || a=="-h") {
            std::cout<<argv[0]<<" [--think] [--think-budget N] [--no-spare] [--ctx 32768] [--tokens N] [--seed N] [--greedy] [--prompt TEXT | --stdin | --serve]\n"
                <<"--quant iq2|iq3|q4_k_m selects local weights (default "<<quantName(defaultQuant)<<"). IQ2 uses IQ2_XS and IQ3_XXS experts.\n"
                <<"--load hybrid|core|full streams from SSD (default), preloads all except Engram, or preloads everything. All use Metal.\n"
                <<"--final-only returns just the answer for a single --prompt or --stdin request.\n"
                <<"--serve starts a local OpenAI-compatible HTTP API on 127.0.0.1 (for VS Code agents like Cline).\n"
                <<"--port N sets the --serve TCP port (default 8083). --api-key-file PATH requires Bearer/x-api-key auth.\n"
                <<"--model-name NAME sets the model ID reported by /v1/models (default qwen4-35b-a3b).\n"
                <<"Replies can use the remaining context. --tokens sets a smaller per-reply limit including reasoning.\n"
                <<"--think-budget enables Think and caps reasoning (default 2048). The answer always gets at least as much room as reasoning.\n"
                <<"Testing options: --draft 0..7 --no-lookup --batch 1..8 --full-draft --eval 1..8 --check\n";
            return 0;
        } else if(a=="--quant"){
            auto name=arg();
            if(name=="iq2" || name=="IQ2") config.quant=Quant::IQ2;
            else if(name=="iq3" || name=="IQ3") config.quant=Quant::IQ3;
            else if(name=="q4_k_m" || name=="Q4_K_M" || name=="q4") config.quant=Quant::Q4;
            else throw runtime_error("Expected --quant iq2, iq3 or q4_k_m");
        } else if(a=="--load"){
            auto mode=arg();
            if(mode=="hybrid") config.mode=LoadMode::Hybrid;
            else if(mode=="core") config.mode=LoadMode::Core;
            else if(mode=="full") config.mode=LoadMode::Full;
            else throw runtime_error("Expected --load hybrid, core or full");
        } else if(a=="--think") o.thinking=true;
        else if(a=="--final-only") finalOnly=true;
        else if(a=="--greedy") o.greedy=true;
        else if(a=="--ctx") o.ctx=num(16,32768);
        else if(a=="--tokens") o.limit=num(1,32768);
        else if(a=="--think-budget") {o.thinking=true;o.thinkBudget=num(0,32768);}
        else if(a=="--draft") {o.draft=num(0,7); o.adaptive=false;}
        else if(a=="--batch") o.batch=num(1,8);
        else if(a=="--seed") o.seed=num(0,UINT32_MAX);
        else if(a=="--no-spare") o.spare=false;
        else if(a=="--no-lookup") o.lookup=false;
        else if(a=="--full-draft") o.shortlist=Vocab;
        else if(a=="--eval") eval=num(1,8);
        else if(a=="--stdin") {std::ostringstream text;text<<std::cin.rdbuf();input=text.str();once=true;}
        else if(a=="--prompt") {input=arg();once=true;}
        else if(a=="--serve") serve=true;
        else if(a=="--port") serverCfg.port=uint16_t(num(1,65535));
        else if(a=="--api-key-file") apiKeyPath=arg();
        else if(a=="--model-name") {serverCfg.modelName=arg(); if(serverCfg.modelName.empty()) throw runtime_error("--model-name cannot be empty");}
        else throw runtime_error("Unknown option "+a);
    }
    if(finalOnly && (!once || eval || serve)) throw runtime_error("--final-only requires --stdin or --prompt");
    if(serve && (once || eval)) throw runtime_error("--serve cannot be combined with --prompt, --stdin or --eval");
    if(!apiKeyPath.empty()){
        if(!serve) throw runtime_error("--api-key-file requires --serve");
        serverCfg.apiKey=openai::readApiKeyFile(apiKeyPath);
    }
    if(finalOnly || serve) o.timings=false;
    if(serve) o.keepWarm=true;
    config.verifyFiles(!eval && o.draft);
    Engine::checkPreload(config,!eval && o.draft);
    if(eval){
        Engine engine(2048,false,config);
        evaluate(engine,eval,o.batch);
        return 0;
    }
    double begin=now();
    Engine engine(o.ctx,o.draft>0,config);
    Tokenizer tokenizer(tokenizerFile(config.quant).path);
    Session session(engine,tokenizer,o);
    std::cerr<<"Qwen4 "<<quantName(config.quant)<<" on "<<engine.gpu.dev.name.UTF8String<<" | "<<o.ctx<<" tokens | "
             <<(config.streamed()?"SSD streaming":modeName(config.mode))<<" | ready in "<<now()-begin<<" s\n";
    if(serve){
        openai::OpenAIServer server(session,serverCfg,o);
        return server.run();
    }
    if(finalOnly){
        FinalAnswer answer(o.thinking);
        session.emit=[&](int token,const string &piece){answer.accept(token,piece);};
        try {session.turn(input);}
        catch(const std::length_error &e){std::cerr<<e.what()<<"\n"; return 2;}
        catch(const ResourcePause &e){std::cerr<<e.what()<<"\n"; return 3;}
        std::cout<<answer.result();
        if(session.stats.truncated) std::cerr<<"reply-truncated\n";
    }
    else if(once) session.turn(input);
    else {
        std::cerr<<"Use /clear to reset, /exit to quit, or /paste and a line with /end for multiline input.\n";
        std::string line;
        while(std::cerr<<"\n> " && std::getline(std::cin,line)){
            if(line=="/exit") break;
            if(line=="/clear") {session.clear();continue;}
            if(line=="/paste"){
                std::string text;
                while(std::getline(std::cin,line) && line!="/end") text+=line+"\n";
                line=std::move(text);
            }
            if(line.empty()) continue;
            try {session.turn(line);}
            catch(const std::length_error &e){std::cerr<<e.what()<<" Use /clear to reset.\n";}
            catch(const ResourcePause &e){std::cerr<<e.what()<<" Earlier messages are preserved.\n";}
        }
    }
    return 0;
}
int main(int argc,char **argv) {
    @autoreleasepool {
        try {return app(argc,argv);}
        catch(const ResourcePause &e) {std::cerr<<"Qwen4 error: "<<e.what()<<"\n"; return 3;}
        catch(const std::exception &e) {std::cerr<<"Qwen4 error: "<<e.what()<<"\n"; return 1;}
    }
}
