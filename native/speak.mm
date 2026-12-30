// Speaks text with Supertonic 3 on the CPU. A separate program, so all of its memory returns to
// macOS when it exits. It opens no network connection and writes no files.
//
// Usage: AneesSpeak <model folder>
// Reads one JSON object per line: {"id":1,"text":"Hello","lang":"en","voice":"F1","speed":1.05,"steps":8}
// Writes, for each line: id and sample count as little-endian uint32, then mono 16-bit PCM.
// A count of 0xffffffff reports a failure. The first record has id 0 and holds the sample rate.
#import <Foundation/Foundation.h>
#include <onnxruntime_cxx_api.h>
#include <cmath>
#include <map>
#include <random>
#include <stdexcept>
#include <unistd.h>
#include <vector>

namespace {
constexpr uint32_t failed=0xffffffff;
constexpr NSUInteger longest=600;

[[noreturn]] void fail(NSString *message){throw std::runtime_error(message.UTF8String);}

id json(NSString *path){
    NSData *data=[NSData dataWithContentsOfFile:path];
    id value=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
    if(!value) fail([@"Cannot read " stringByAppendingString:path.lastPathComponent]);
    return value;
}

void put(const void *data,size_t size){
    auto p=static_cast<const char *>(data);
    while(size){
        auto n=write(STDOUT_FILENO,p,size);
        if(n<0 && errno==EINTR) continue;
        if(n<=0) exit(0);
        p+=n; size-=size_t(n);
    }
}

void record(uint32_t id,uint32_t count,const std::vector<int16_t> &pcm={}){
    uint32_t head[]={id,count};
    put(head,sizeof head);
    if(!pcm.empty()) put(pcm.data(),pcm.size()*sizeof(int16_t));
}

struct Floats {std::vector<float> data; std::vector<int64_t> shape;};

void flatten(id value,std::vector<float> &out){
    if([value isKindOfClass:NSArray.class]) for(id item in value) flatten(item,out);
    else if([value isKindOfClass:NSNumber.class]) out.push_back([value floatValue]);
    else fail(@"Voice style is invalid");
}

Floats style(NSDictionary *part){
    Floats f;
    flatten(part[@"data"],f.data);
    size_t n=1;
    for(NSNumber *d in part[@"dims"]){f.shape.push_back(d.longLongValue); n*=size_t(d.longLongValue);}
    if(f.shape.size()!=3 || n!=f.data.size()) fail(@"Voice style is invalid");
    return f;
}

struct Voice {Floats sound,pace;};

struct Speaker {
    NSString *folder;
    Ort::Env env{ORT_LOGGING_LEVEL_ERROR,"speak"};
    Ort::MemoryInfo memory=Ort::MemoryInfo::CreateCpu(OrtDeviceAllocator,OrtMemTypeDefault);
    Ort::Session duration{nullptr},encoder{nullptr},estimator{nullptr},vocoder{nullptr};
    std::vector<int64_t> index;
    std::map<std::string,Voice> voices;
    int rate,chunk,channels;
    std::mt19937 random{std::random_device{}()};

    explicit Speaker(NSString *path):folder(path){
        NSDictionary *config=json([path stringByAppendingPathComponent:@"onnx/tts.json"]);
        int factor=[config[@"ttl"][@"chunk_compress_factor"] intValue];
        rate=[config[@"ae"][@"sample_rate"] intValue];
        chunk=[config[@"ae"][@"base_chunk_size"] intValue]*factor;
        channels=[config[@"ttl"][@"latent_dim"] intValue]*factor;
        if(rate<8000 || chunk<=0 || channels<=0) fail(@"tts.json is invalid");
        for(NSNumber *n in json([path stringByAppendingPathComponent:@"onnx/unicode_indexer.json"])) index.push_back(n.longLongValue);
        Ort::SessionOptions options;
        // Performance cores only. More threads finish barely sooner and slow the language model.
        options.SetIntraOpNumThreads(4);
        options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
        // Sentences differ in length, so cached buffers would only pile up.
        options.DisableCpuMemArena();
        options.DisableMemPattern();
        options.AddConfigEntry("session.intra_op.allow_spinning","0");
        auto open=[&](NSString *name){
            return Ort::Session(env,[[path stringByAppendingPathComponent:@"onnx"] stringByAppendingPathComponent:name].fileSystemRepresentation,options);
        };
        duration=open(@"duration_predictor.onnx");
        encoder=open(@"text_encoder.onnx");
        estimator=open(@"vector_estimator.onnx");
        vocoder=open(@"vocoder.onnx");
    }

    const Voice &voice(NSString *name){
        auto key=std::string(name.UTF8String);
        auto found=voices.find(key);
        if(found!=voices.end()) return found->second;
        if([name rangeOfString:@"^[FM][1-9]$" options:NSRegularExpressionSearch].location==NSNotFound) fail(@"Unknown voice");
        NSDictionary *d=json([folder stringByAppendingFormat:@"/voice_styles/%@.json",name]);
        return voices[key]={style(d[@"style_ttl"]),style(d[@"style_dp"])};
    }

    /// The model reads fully decomposed characters. For example أ is an alef followed by a hamza.
    std::vector<int64_t> tokens(NSString *text,NSString *lang){
        NSString *t=text.decomposedStringWithCompatibilityMapping;
        NSArray *swaps=@[@[@"[–‑—]",@"-"],@[@"[“”«»]",@"\""],@[@"[‘’´`]",@"'"],@[@"؛",@"،"],@[@"[_\\[\\]|/#→←<>{}*]",@" "],
                         @[@"[♥☆♡©\\\\\\p{So}\\p{Cs}\\p{Cf}]",@""],@[@"\\s+",@" "]];
        for(NSArray *swap in swaps)
            t=[t stringByReplacingOccurrencesOfString:swap[0] withString:swap[1] options:NSRegularExpressionSearch range:NSMakeRange(0,t.length)];
        t=[t stringByReplacingOccurrencesOfString:@" ([,.!?;:،؛؟])" withString:@"$1" options:NSRegularExpressionSearch range:NSMakeRange(0,t.length)];
        t=[t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if([t rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet].location==NSNotFound) return {};
        if([t rangeOfString:@"[.!?;:,'\")…。」』】〉》؟،؛।]$" options:NSRegularExpressionSearch].location==NSNotFound) t=[t stringByAppendingString:@"."];
        t=[NSString stringWithFormat:@"<%@>%@</%@>",lang,t,lang];
        std::vector<int64_t> ids;
        for(NSUInteger i=0;i<t.length;i++){
            auto c=[t characterAtIndex:i];
            if(c<index.size() && index[c]>=0) ids.push_back(index[c]);
        }
        return ids;
    }

    template<class T> Ort::Value tensor(const std::vector<T> &data,const std::vector<int64_t> &shape){
        return Ort::Value::CreateTensor<T>(memory,const_cast<T *>(data.data()),data.size(),shape.data(),shape.size());
    }

    template<size_t N> Ort::Value run(Ort::Session &session,const char *const (&names)[N],Ort::Value (&inputs)[N],const char *output){
        return std::move(session.Run(Ort::RunOptions{nullptr},names,inputs,N,&output,1).front());
    }

    std::vector<int16_t> say(NSString *text,NSString *lang,NSString *name,float speed,int steps){
        auto ids=tokens(text,lang);
        if(ids.empty()) return {};
        const Voice &v=voice(name);
        std::vector<int64_t> line={1,int64_t(ids.size())},maskShape={1,1,line[1]};
        std::vector<float> mask(ids.size(),1);
        Ort::Value paceIn[]={tensor(ids,line),tensor(v.pace.data,v.pace.shape),tensor(mask,maskShape)};
        auto seconds=run(duration,{"text_ids","style_dp","text_mask"},paceIn,"duration").template GetTensorData<float>()[0]/speed;
        if(!std::isfinite(seconds) || seconds<=0 || seconds>120) fail(@"Speech length is invalid");
        Ort::Value textIn[]={tensor(ids,line),tensor(v.sound.data,v.sound.shape),tensor(mask,maskShape)};
        auto words=run(encoder,{"text_ids","style_ttl","text_mask"},textIn,"text_emb");
        auto wordsShape=words.GetTensorTypeAndShapeInfo().GetShape();
        auto wordsData=words.GetTensorMutableData<float>();
        auto wordsSize=words.GetTensorTypeAndShapeInfo().GetElementCount();

        auto samples=size_t(seconds*rate);
        auto length=int64_t((samples+size_t(chunk)-1)/size_t(chunk));
        std::vector<int64_t> shape={1,channels,length},one={1},soundMask={1,1,length};
        std::vector<float> latent(size_t(channels*length)),active(size_t(length),1),total={float(steps)};
        std::normal_distribution<float> noise;
        for(auto &x:latent) x=noise(random);
        for(int step=0;step<steps;step++){
            std::vector<float> current={float(step)};
            Ort::Value in[]={tensor(latent,shape),Ort::Value::CreateTensor<float>(memory,wordsData,wordsSize,wordsShape.data(),wordsShape.size()),
                tensor(v.sound.data,v.sound.shape),tensor(mask,maskShape),tensor(active,soundMask),tensor(total,one),tensor(current,one)};
            auto next=run(estimator,{"noisy_latent","text_emb","style_ttl","text_mask","latent_mask","total_step","current_step"},in,"denoised_latent");
            if(next.GetTensorTypeAndShapeInfo().GetElementCount()!=latent.size()) fail(@"Speech model returned an unexpected size");
            auto data=next.GetTensorData<float>();
            latent.assign(data,data+latent.size());
        }
        Ort::Value soundIn[]={tensor(latent,shape)};
        auto wave=run(vocoder,{"latent"},soundIn,"wav_tts");
        auto count=std::min(samples,wave.GetTensorTypeAndShapeInfo().GetElementCount());
        auto data=wave.GetTensorData<float>();
        std::vector<int16_t> pcm(count);
        for(size_t i=0;i<count;i++) pcm[i]=int16_t(std::lround(std::clamp(std::isfinite(data[i])?data[i]:0.f,-1.f,1.f)*32767));
        return pcm;
    }
};
}

int main(int argc,char **argv){
    @autoreleasepool {
        signal(SIGPIPE,SIG_IGN);
        if(argc!=2){fprintf(stderr,"Usage: AneesSpeak <model folder>\n"); return 2;}
        try {
            Speaker speaker(@(argv[1]));
            record(0,uint32_t(speaker.rate));
            char *line=nullptr; size_t room=0; ssize_t n;
            while((n=getline(&line,&room,stdin))>0) @autoreleasepool {
                uint32_t number=0;
                try {
                    NSDictionary *q=[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:size_t(n)] options:0 error:nil];
                    if(![q isKindOfClass:NSDictionary.class] || ![q[@"id"] isKindOfClass:NSNumber.class]) fail(@"Request is invalid");
                    number=[q[@"id"] unsignedIntValue];
                    NSString *text=q[@"text"],*lang=q[@"lang"],*voice=q[@"voice"];
                    for(id s in @[text?:@0,lang?:@0,voice?:@0]) if(![s isKindOfClass:NSString.class]) fail(@"Request is invalid");
                    if(text.length>longest || [lang rangeOfString:@"^[a-z]{2}$" options:NSRegularExpressionSearch].location==NSNotFound) fail(@"Request is invalid");
                    float speed=q[@"speed"]?[q[@"speed"] floatValue]:1.05f;
                    int steps=q[@"steps"]?[q[@"steps"] intValue]:8;
                    auto pcm=speaker.say(text,lang,voice,std::clamp(speed,0.7f,2.f),std::clamp(steps,2,16));
                    record(number,uint32_t(pcm.size()),pcm);
                } catch(const std::exception &e){
                    fprintf(stderr,"%s\n",e.what());
                    record(number,failed);
                }
            }
            free(line);
        } catch(const std::exception &e){fprintf(stderr,"%s\n",e.what()); return 1;}
    }
    // Skip library teardown. The process is over and macOS takes the memory back at once.
    fflush(stderr); _exit(0);
}
