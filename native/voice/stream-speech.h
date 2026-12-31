#pragma once
// Private to speech.mm. Protocol v1: "start ID [auto|auto-en|auto-ar]", "pcm ID BYTES" +
// exactly BYTES little-endian float32 samples, "finish ID", "cancel ID",
// "release", "quit". Headers end in LF. The host gives each turn a fresh
// epoch-qualified ID and drains JSON lines even while cancelling.
#include <atomic>
#include <charconv>
#include <chrono>
#include <condition_variable>
#include <mutex>
#include <string_view>
#include <thread>

namespace {
struct SpeechStream {
    static constexpr size_t frame=512, limit=30*rate, chunk=16384;
    static_assert(sizeof(float)==4 && rate==16000);
    struct Turn {
        NSString *key;
        bool automatic;
        const char *language;
        std::atomic_bool cancelled{false};
        // The reader publishes an immutable prefix under the lock. Never
        // resize or reuse it while the decoder may be reading the samples.
        std::unique_ptr<float[]> pcm{new float[limit]};
        size_t count=0;
        bool finished=false;
        // How sure the words are. Written by the decoder before the final event.
        double confidence=0;
        Turn(NSString *key,std::string_view option):key(key),automatic(!option.empty()),
            language(option=="auto-en"?"en":option=="auto-ar"?"ar":nullptr){}
    };
    std::mutex mutex;
    std::condition_variable wake;
    std::shared_ptr<Turn> current;
    bool stopping=false,release=false;
    std::thread worker;

    SpeechStream():worker([this]{run();}){}
    ~SpeechStream(){
        {
            std::lock_guard lock(mutex);
            if(current) current->cancelled=true;
            current.reset();
            stopping=true;
        }
        wake.notify_one();
        worker.join();
    }

    // Serialize output with state transitions. No text or audio to stderr,
    // including on failure. A closed pipe means the session is gone.
    static void send(NSString *type,NSString *key=nil,NSString *value=nil,NSDictionary *details=nil) noexcept {
        NSMutableDictionary *event=[@{@"v":@1,@"type":type} mutableCopy];
        if(details) [event addEntriesFromDictionary:details];
        if(key) event[@"id"]=key;
        if(value) event[[type isEqual:@"error"]?@"error":@"text"]=value;
        try {sendEvent(event);} catch(...) {_exit(1);}
    }
    void stopTurn(NSString *reason=nil){
        current->cancelled=true;
        send(reason?@"error":@"cancelled",current->key,reason);
        current.reset();
        wake.notify_one();
    }
    void update(Turn &turn,NSString *type,NSString *text=nil){
        std::lock_guard lock(mutex);
        if(current.get()==&turn) send(type,turn.key,text);
    }

    // Called only on the input thread. Always consume an entire valid PCM
    // frame, even if its ID is stale. A malformed length cannot be resynced.
    int readCommands(){
        send(@"ready");
        char header[128];
        float samples[chunk];
        while(fgets(header,sizeof header,stdin)) @autoreleasepool {
            std::string_view line(header);
            if(line.empty() || line.back()!='\n') return 2;
            line.remove_suffix(1);
            if(line=="quit") return 0;
            if(line=="release"){
                std::lock_guard lock(mutex);
                release=true;
                wake.notify_one();
                continue;
            }
            auto sep=line.find(' ');
            if(sep==line.npos) return 2;
            auto op=line.substr(0,sep);
            line.remove_prefix(sep+1);
            sep=line.find(' ');
            auto name=line.substr(0,sep);
            if(name.empty() || name.size()>80 || name.find_first_not_of(
                "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.:-")!=name.npos) return 2;
            NSString *key=[[NSString alloc] initWithBytes:name.data() length:name.size() encoding:NSASCIIStringEncoding];
            auto arg=sep==line.npos?std::string_view{}:line.substr(sep+1);
            size_t n=0;
            if(op=="pcm"){
                if(arg.empty()) return 2;
                auto end=arg.data()+arg.size();
                auto parsed=std::from_chars(arg.data(),end,n);
                if(parsed.ec!=std::errc{} || parsed.ptr!=end || !n || n>sizeof samples || n%sizeof(float)) return 2;
                if(fread(samples,1,n,stdin)!=n) return 2;
                n/=sizeof(float);
            }else if(op=="start"){
                if(sep!=line.npos && arg!="auto" && arg!="auto-en" && arg!="auto-ar") return 2;
            }else if((op!="finish" && op!="cancel") || sep!=line.npos) return 2;

            std::lock_guard lock(mutex);
            if(op=="start"){
                if(!current){
                    current=std::make_shared<Turn>(key,arg);
                    send(@"started",key);
                }else if(![key isEqual:current->key]) send(@"error",key,@"Finish or cancel the current recording first.");
            }else if(!current || ![current->key isEqual:key]) continue;
            else if(op=="cancel") stopTurn();
            else if(current->finished) continue;
            else if(op=="finish") current->finished=true;
            else {
                if(n>limit-current->count){
                    stopTurn(@"Recording exceeds 30 seconds. Try a shorter request.");
                    continue;
                }
                if(!std::all_of(samples,samples+n,[](float s){return std::isfinite(s) && std::abs(s)<=1.0f;})){
                    stopTurn(@"Invalid audio samples. Check the microphone input.");
                    continue;
                }
                std::copy_n(samples,n,current->pcm.get()+current->count);
                current->count+=n;
            }
            wake.notify_one();
        }
        return feof(stdin)?0:2;
    }

    // Only this thread touches either model. At most one replacement utterance
    // can be buffered while a cancelled whisper_full() is winding down.
    void run(){
        SpeechModels models;
        for(;;) @autoreleasepool {
            std::unique_lock lock(mutex);
            if(!wake.wait_for(lock,std::chrono::seconds(30),[this]{return stopping || current || release;}))
                release=true;
            if(stopping) return;
            if(release){
                release=false;
                lock.unlock();
                models={};
                continue;
            }
            auto turn=current;
            lock.unlock();
            NSString *result=nil,*error=nil;
            try {result=recognize(*turn,models);}
            catch(const Unavailable &){error=@"Speech model unavailable. Verify the local speech files.";}
            catch(const std::exception &){error=@"Could not recognize speech. Try recording again.";}
            lock.lock();
            if(current!=turn) continue;
            send(error?@"error":@"final",turn->key,error?:result,error || !result.length?nil:
                 @{@"confidence":@(turn->confidence)});
            current.reset();
        }
    }

    // Provisional captions never authorize submission or an action.
    struct Caption {
        SpeechStream &stream;
        Turn &turn;
        bool emitPartial;
        NSMutableString *text=[NSMutableString new];
        bool overflow=false;
        static void append(whisper_context *,whisper_state *state,int added,void *ptr){
            auto &c=*static_cast<Caption *>(ptr);
            if(c.turn.cancelled || c.overflow) return;
            int end=whisper_full_n_segments_from_state(state);
            auto before=c.text.length;
            for(int i=end-added;i<end;i++){
                if(whisper_full_get_segment_no_speech_prob_from_state(state,i)>0.80f) continue;
                auto raw=whisper_full_get_segment_text_from_state(state,i);
                NSString *part=raw?[NSString stringWithUTF8String:raw]:nil;
                if(!part.length) continue;
                if(c.text.length+part.length>8192){c.overflow=true;return;}
                [c.text appendString:part];
            }
            if(c.emitPartial && c.text.length>before) c.stream.update(c.turn,@"partial",c.text);
        }
    };

    NSString *decode(Turn &turn,SpeechModels &models,size_t begin,size_t end,bool preview){
        models.loadSpeech(true);
        if(turn.cancelled) return nil;
        Caption caption{*this,turn,preview};
        auto params=SpeechModels::options();
        if(turn.language){
            // Keep Whisper's native full 30-second encoder window (audio_ctx = 0).
            // Truncating audio_ctx on large-v3-turbo distorts encoder positional
            // embeddings, causing garbled words and duplicated phrases on short
            // noisy utterances. Default temperature_inc (0.2) keeps entropy
            // fallback active.
            params.language=turn.language;
            if(turn.automatic){
                if(strcmp(turn.language,"en")==0){
                    params.initial_prompt="Please help me with Outlook New Mail, From and To text boxes, Finder Desktop, Chrome, Safari, Excel, and GitHub Desktop. Open ItsPaint, then draw a ship, a sheep, a car and a house. Undo. Erase the canvas. Please erase the canvas, then draw a banana again.";
                }else if(strcmp(turn.language,"ar")==0){
                    params.initial_prompt="افتح blank workbook. اعمل double click على الملف. دوس على زرار cancel. افتح إكسل. افتح يوتيوب. افتح تاني فيديو. افتح الفيديو التالت. اقفل التاب. ارجع تاني. انزل تحت. اطلع فوق. عرفت إزاي؟ ساعدني في استخدام أوتلوك وكروم ويوتيوب وفايندر وإكسل على سطح المكتب. افتح إتس بينت. امسح الشاشة. ارسم ولد وسفينة وسيارة وبيت على اليمين.";
                }
            }
            const int durationTokens=std::clamp(int(((end-begin)*14)/rate)+24,32,224);
            params.max_tokens=preview?std::min(durationTokens,64):durationTokens;
        }else if(preview){
            params.max_tokens=64;
        }
        params.new_segment_callback=Caption::append;
        params.new_segment_callback_user_data=&caption;
        params.abort_callback=[](void *p){return static_cast<Turn *>(p)->cancelled.load();};
        params.abort_callback_user_data=&turn;
        int status=whisper_full(models.recognizer.get(),params,turn.pcm.get()+begin,int(end-begin));
        if(status || caption.overflow) throw std::runtime_error("Recognition failed");
        if(!preview){
            // The geometric mean of the word pieces' probabilities.
            auto ctx=models.recognizer.get();
            double sum=0;
            unsigned pieces=0;
            for(int i=0;i<whisper_full_n_segments(ctx);i++) for(int j=0;j<whisper_full_n_tokens(ctx,i);j++){
                if(whisper_full_get_token_id(ctx,i,j)>=whisper_token_eot(ctx)) continue;
                sum+=std::log(std::max(1e-4f,whisper_full_get_token_p(ctx,i,j)));
                ++pieces;
            }
            turn.confidence=pieces?std::exp(sum/pieces):0;
        }
        return [caption.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    }

    NSString *recognize(Turn &turn,SpeechModels &models){
        // Silero v6.2.0 uses 32 ms windows. Never zero-pad arbitrary pipe
        // fragments or carry recurrent state from another utterance.
        size_t done=0,begin=0,end=0,available=0,nextPreview=0;
        unsigned positive=0,negative=0,voiced=0;
        bool onset=false,finished=false;
        if(turn.automatic){
            // The input thread can keep buffering while the models warm up.
            models.loadVad();
            models.loadSpeech(true);
            update(turn,@"listening");
        }
        if(models.vad) whisper_vad_reset_state(models.vad.get());
        while(!finished){
            {
                std::unique_lock lock(mutex);
                if(!wake.wait_for(lock,std::chrono::seconds(35),[&]{
                    return turn.cancelled || turn.finished || (!end && turn.count>=done+frame);
                })) throw std::runtime_error("Recording timed out");
                if(turn.cancelled) return nil;
                finished=turn.finished;
                available=turn.count;
            }
            const size_t count=(available-done)/frame;
            if(!count || end) continue;
            models.loadVad();
            auto vad=models.vad.get();
            if(!whisper_vad_detect_speech_no_reset(vad,turn.pcm.get()+done,int(count*frame)) ||
               whisper_vad_n_probs(vad)!=int(count)) throw std::runtime_error("Speech detection failed");
            auto probs=whisper_vad_probs(vad);
            for(size_t i=0;i<count;i++){
                float p=probs[i];
                positive=p>.60f?positive+1:0;
                negative=p<.35f?negative+1:0;
                if(p>.60f) ++voiced;
                if(!onset && positive==3){
                    onset=true;
                    const size_t through=done+(i+1)*frame;
                    begin=through>11*frame?through-11*frame:0; // 3 onset + 8 pre-roll
                    nextPreview=through+rate*3/2;
                    if(turn.automatic) update(turn,@"onset");
                }
                if(turn.automatic && onset && voiced>=5 && negative>=12){
                    end=done+(i+1)*frame;
                    update(turn,@"endpoint");
                    break;
                }
            }
            done+=count*frame;
            if(turn.language && !finished && !end && onset && done>=nextPreview && negative<4){
                // A fresh final decode is always required after the endpoint.
                // Never start a preview when the input queue is behind.
                bool caughtUp;
                {
                    std::lock_guard guard(mutex);
                    caughtUp=!turn.finished && turn.count-done<rate/4;
                }
                if(caughtUp) @autoreleasepool {
                    decode(turn,models,begin,done,true);
                    nextPreview=done+(done-begin<rate*10?rate*2:rate*4);
                }
            }
        }
        if(turn.cancelled || !onset || voiced<5) return @"";
        if(turn.automatic && !end) throw std::runtime_error("No speech endpoint");
        if(!turn.automatic) begin=0;
        if(!end) end=available;
        return decode(turn,models,begin,end,false);
    }
};

static int streamSpeech(){
    try {
        int status=SpeechStream().readCommands();
        if(status) SpeechStream::send(@"error",nil,@"Invalid speech stream frame.");
        return status;
    }catch(const std::exception &){
        SpeechStream::send(@"error",nil,@"Speech worker unavailable.");
        return 1;
    }
}
}
