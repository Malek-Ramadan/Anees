// The default movie process still exits before Qwen encodes pictures.
// Voice sessions use a separate --stream process. Only pipes carry user data.
#include "attachment-audio.h"
#include "whisper.h"
#import <CommonCrypto/CommonDigest.h>
#include <cstdio>
#include <string>

namespace {
constexpr size_t rate=WHISPER_SAMPLE_RATE, block=90*rate, maxChars=80000;
struct Excerpt {};
struct Unavailable {};
using Vad=std::unique_ptr<whisper_vad_context,decltype(&whisper_vad_free)>;
using Recognizer=std::unique_ptr<whisper_context,decltype(&whisper_free)>;

void sendEvent(NSDictionary *object){
    NSData *line=[NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    if(!line || fwrite(line.bytes,1,line.length,stdout)!=line.length ||
       fputc('\n',stdout)==EOF || fflush(stdout)) throw std::runtime_error("Output closed");
}

NSData *verified(NSString *path,NSUInteger bytes,const char *sha){
    NSData *data=[NSData dataWithContentsOfFile:path options:NSDataReadingMappedAlways error:nil];
    if(data.length!=bytes) throw Unavailable();
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes,(CC_LONG)data.length,digest);
    char hex[65];
    for(unsigned i=0;i<sizeof digest;i++) snprintf(hex+i*2,3,"%02x",digest[i]);
    if(strcmp(sha,hex)) throw Unavailable();
    return data;
}

struct SpeechModels {
    Vad vad{nullptr,whisper_vad_free};
    Recognizer recognizer{nullptr,whisper_free};

    void loadVad(){
        if(vad) return;
        NSString *path=@"models/ggml-silero-v6.2.0.bin";
        verified(path,885098,"2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987");
        auto vp=whisper_vad_default_context_params();
        vp.use_gpu=false; vp.n_threads=2;
        vad.reset(whisper_vad_init_from_file_with_params(path.fileSystemRepresentation,vp));
        if(!vad) throw Unavailable();
    }

    // Voice commands use large-v3 when it is installed. Its larger decoder mishears far
    // fewer Arabic words than turbo. Long movie tracks keep the quicker turbo model.
    void loadSpeech(bool precise=false){
        if(recognizer) return;
        NSString *large=@"models/ggml-large-v3-q5_0.bin";
        auto data=precise && [NSFileManager.defaultManager fileExistsAtPath:large]?
            verified(large,1081140203,"d75795ecff3f83b5faa89d1900604ad8c780abd5739fae406de19f23ecd98ad1"):
            verified(@"models/ggml-large-v3-turbo-q5_0.bin",574041195,
                     "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2");
        auto params=whisper_context_default_params();
        params.use_gpu=true;
        params.flash_attn=true;
        recognizer.reset(whisper_init_from_buffer_with_params(const_cast<void *>(data.bytes),data.length,params));
        if(!recognizer) throw Unavailable();
    }

    static whisper_full_params options(){
        auto p=whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
        p.language="auto"; p.translate=false;
        p.no_context=true; p.n_threads=4;
        p.print_progress=p.print_special=p.print_realtime=p.print_timestamps=false;
        p.suppress_nst=true; p.greedy.best_of=1;
        return p;
    }
};

struct MovieSpeech : SpeechModels {
    std::vector<float> samples;
    size_t offset=0;
    bool audible=false;
    NSMutableString *text=[NSMutableString new];
    MovieSpeech(){samples.reserve(block+4096);}

    // Split near a quiet boundary in the final eight seconds of a long block.
    size_t split() const {
        size_t cut=block;
        double minimum=1e30;
        for(size_t i=block-8*rate;i+rate/10<=block;i+=rate/10){
            double power=0;
            for(size_t j=i;j<i+rate/10;j++) power+=samples[j]*samples[j];
            if(power<=minimum){minimum=power;cut=i+rate/20;}
        }
        return cut;
    }

    void transcribe(size_t count){
        if(!count) return;
        // Exclude digital silence before loading either network.
        float peak=0;
        for(size_t i=0;i<count;i++) peak=std::max(peak,std::abs(samples[i]));
        if(peak<0.0001f) return;
        audible=true;
        if(count<rate/5) return;
        loadVad();
        auto options=whisper_vad_default_params();
        options.min_silence_duration_ms=400;
        options.speech_pad_ms=250;
        std::unique_ptr<whisper_vad_segments,decltype(&whisper_vad_free_segments)> ranges(
            whisper_vad_segments_from_samples(vad.get(),options,samples.data(),int(count)),whisper_vad_free_segments);
        if(!ranges) throw std::runtime_error("Speech detection failed");
        auto n=whisper_vad_segments_n_segments(ranges.get());
        if(!n) return;
        loadSpeech();
        auto ctx=recognizer.get();
        // Exclude long silent gaps. The detector and Whisper both use centiseconds.
        for(int i=0;i<n;){
            auto a=whisper_vad_segments_get_segment_t0(ranges.get(),i);
            auto b=whisper_vad_segments_get_segment_t1(ranges.get(),i++);
            while(i<n && whisper_vad_segments_get_segment_t0(ranges.get(),i)-b<200)
                b=whisper_vad_segments_get_segment_t1(ranges.get(),i++);
            size_t begin=std::min(count,size_t(std::max(0.f,a))*(rate/100));
            size_t end=std::min(count,size_t(std::max(0.f,b))*(rate/100));
            if(end<=begin) continue;
            auto p=SpeechModels::options();
            if(whisper_full(ctx,p,samples.data()+begin,int(end-begin))) throw std::runtime_error("Recognition failed");
            for(int j=0;j<whisper_full_n_segments(ctx);j++){
                if(whisper_full_get_segment_no_speech_prob(ctx,j)>0.80f) continue;
                auto raw=whisper_full_get_segment_text(ctx,j);
                if(!raw) continue;
                NSString *part=[[NSString stringWithUTF8String:raw] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if(!part.length) continue;
                auto t=(offset+begin)/rate+size_t(std::max<int64_t>(0,whisper_full_get_segment_t0(ctx,j)))/100;
                NSString *line=[NSString stringWithFormat:@"[%02zu:%02zu] %@\n",t/60,t%60,part];
                if(text.length+line.length>maxChars) throw Excerpt();
                [text appendString:line];
            }
        }
    }
    void append(const float *src,size_t count){
        samples.insert(samples.end(),src,src+count);
        if(samples.size()>=block) @autoreleasepool {
            size_t cut=split();
            transcribe(cut);
            samples.erase(samples.begin(),samples.begin()+cut);
            offset+=cut;
            sendEvent(@{@"seconds":@(offset/rate)});
        }
    }
    void run(NSURL *url){
        bool limited=false;
        try {
            auto track=qfiles::audio::decode(url,[]{return false;},[this](const float *src,size_t n){append(src,n);});
            if(track==qfiles::audio::Track::Missing){sendEvent(@{@"state":@"missing"});return;}
            transcribe(samples.size());
        }catch(const Excerpt &){ limited=true; }
        sendEvent(@{@"state":text.length?@"speech":audible?@"unclear":@"silent",
                    @"transcript":text,@"partial":@(limited)});
    }
};
}
#include "voice/stream-speech.h"

int main(int argc,const char **argv){
    @autoreleasepool {
        if(isatty(STDIN_FILENO) || isatty(STDOUT_FILENO)) return 1;
        whisper_log_set([](enum ggml_log_level,const char *,void *){},nullptr);
        if(argc==2 && !strcmp(argv[1],"--stream")) return streamSpeech();
        if(argc!=1) return 2;
        try {
            auto line=[NSFileHandle.fileHandleWithStandardInput readDataToEndOfFile];
            auto path=[[NSString alloc] initWithData:line encoding:NSUTF8StringEncoding];
            if(!path.isAbsolutePath) return 2;
            MovieSpeech speech;
            speech.run([NSURL fileURLWithPath:path]);
        }catch(const Unavailable &){sendEvent(@{@"state":@"unavailable"});}
         catch(const std::exception &){sendEvent(@{@"state":@"failed"});}
    }
    return 0;
}
