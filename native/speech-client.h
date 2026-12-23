#pragma once
#include <poll.h>
#include <cerrno>

namespace qfiles {
struct Speech {
    NSString *label=@"audio processing failed";
    NSString *text=nil;
    bool partial=false;
};

// Isolate model allocations in a short-lived helper. No paths or transcripts
// go into command arguments, logs, user defaults or temporary files.
static inline Speech transcribe(NSURL *url,const std::function<bool()> &cancel,
                                const std::function<void(NSString *)> &progress){
    auto task=[NSTask new];
    task.executableURL=[NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Contents/Helpers/QwenSpeech"];
    task.currentDirectoryURL=[NSURL fileURLWithPath:NSFileManager.defaultManager.currentDirectoryPath isDirectory:YES];
    auto input=[NSPipe pipe], output=[NSPipe pipe];
    task.standardInput=input;
    task.standardOutput=output;
    task.standardError=NSFileHandle.fileHandleWithNullDevice;
    task.qualityOfService=NSQualityOfServiceUtility;
    if(cancel()) throw q4::Cancelled();
    q4::checkPressure();
    if(![task launchAndReturnError:nil]) return {@"transcription unavailable"};
    @try {
        if(![input.fileHandleForWriting writeData:[url.path dataUsingEncoding:NSUTF8StringEncoding] error:nil]) return {};
        [input.fileHandleForWriting closeFile];
        pollfd handle{output.fileHandleForReading.fileDescriptor,POLLIN,0};
        std::string pending;
        NSDictionary *result=nil;
        auto updated=NSProcessInfo.processInfo.systemUptime;
        for(;;) @autoreleasepool {
            if(cancel()) throw q4::Cancelled();
            q4::checkPressure();
            if(NSProcessInfo.processInfo.systemUptime-updated>180) return {@"audio processing timed out"};
            int status=poll(&handle,1,80);
            if(!status || (status<0 && errno==EINTR)) continue;
            if(status<0) return {};
            char bytes[8192];
            ssize_t n=read(handle.fd,bytes,sizeof bytes);
            if(n<0 && errno==EINTR) continue;
            if(n<0) return {};
            if(!n) break;
            pending.append(bytes,n);
            if(pending.size()>1024*1024) return {};
            size_t pos;
            while((pos=pending.find('\n'))!=std::string::npos){
                NSData *row=[NSData dataWithBytes:pending.data() length:pos];
                pending.erase(0,pos+1);
                NSDictionary *event=[NSJSONSerialization JSONObjectWithData:row options:0 error:nil];
                if(![event isKindOfClass:NSDictionary.class]) return {};
                updated=NSProcessInfo.processInfo.systemUptime;
                if(event[@"seconds"]){
                    unsigned seconds=[event[@"seconds"] unsignedIntValue];
                    progress([NSString stringWithFormat:@"Transcribing locally…  ·  %u:%02u processed",seconds/60,seconds%60]);
                }else result=event;
            }
        }
        [task waitUntilExit];
        if(task.terminationStatus || !result || !pending.empty()) return {};
        NSString *state=result[@"state"];
        if([state isEqual:@"missing"]) return {@"no audio track"};
        if([state isEqual:@"silent"]) return {@"silent audio track"};
        if([state isEqual:@"unclear"]) return {@"audio present · no clear speech detected"};
        if([state isEqual:@"unavailable"]) return {@"audio present · speech model unavailable"};
        NSString *text=result[@"transcript"];
        if([state isEqual:@"speech"] && [text isKindOfClass:NSString.class] && text.length)
            return {@"speech transcribed",text,bool([result[@"partial"] boolValue])};
        return {};
    } @catch(NSException *) {
        return {};
    } @finally {
        if(task.running){[task terminate];[task waitUntilExit];}
    }
}
}
