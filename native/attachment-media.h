#pragma once
#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <Vision/Vision.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <algorithm>
#include <cmath>
#include <functional>
#include <stdexcept>
#include <string>
#include <vector>

namespace qfiles {
struct Frame {
    unsigned width=0,height=0;
    std::vector<unsigned char> rgb;
    double seconds=0;
    NSString *ocr=@"";
};
static inline bool isImage(NSString *ext) {
    static NSArray *types=@[@"png",@"jpg",@"jpeg",@"jpe",@"jfif",@"heic",@"heif",@"webp",
                            @"avif",@"tiff",@"tif",@"bmp",@"gif"];
    return ext.length && [types containsObject:ext.lowercaseString];
}
static inline bool isVideo(NSString *ext) {
    static NSArray *types=@[@"mp4",@"m4v",@"mov",@"3gp",@"3g2"];
    return ext.length && [types containsObject:ext.lowercaseString];
}

namespace media {
using Cancel=std::function<bool()>;
static inline void check(const Cancel &cancel) {
    if(cancel && cancel()) throw std::runtime_error("Attachment cancelled.");
}
constexpr size_t imageBytes=96*1024*1024;
static inline void local(NSURL *file,bool movie) {
    struct stat st;
    struct statfs fs;
    if(!file.isFileURL || file.host.length || !file.path.isAbsolutePath ||
       !(movie?isVideo(file.pathExtension):isImage(file.pathExtension)) ||
       lstat(file.fileSystemRepresentation,&st) || !S_ISREG(st.st_mode) ||
       (st.st_flags&SF_DATALESS) || statfs(file.fileSystemRepresentation,&fs) || !(fs.f_flags&MNT_LOCAL))
        throw std::runtime_error("Choose a downloaded local image or movie file.");
    if(st.st_size<=0 || (!movie && size_t(st.st_size)>imageBytes))
        throw std::runtime_error("The file is empty or the image exceeds 96 MiB.");
    if(movie){
        // Reject playlists even with a misleading filename. Only ISO media
        // and QuickTime containers are handed to the system decoder.
        int fd=open(file.fileSystemRepresentation,O_RDONLY|O_CLOEXEC|O_NOFOLLOW);
        char head[12];
        ssize_t got=fd<0?-1:pread(fd,head,sizeof head,0);
        if(fd>=0) close(fd);
        if(got==sizeof head){
            std::string atom(head+4,4);
            if(atom=="ftyp" || atom=="wide" || atom=="moov" || atom=="mdat" || atom=="free") return;
        }
        throw std::runtime_error("Choose a self-contained MP4 or QuickTime movie.");
    }
}
static inline NSString *recognizeText(CGImageRef image,bool movie) {
    // Vision runs locally on the oriented preview, before the model resize.
    auto request=[VNRecognizeTextRequest new];
    request.recognitionLevel=movie?VNRequestTextRecognitionLevelFast:VNRequestTextRecognitionLevelAccurate;
    request.usesLanguageCorrection=NO;
    request.automaticallyDetectsLanguage=YES;
    auto handler=[[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
    if(![handler performRequests:@[request] error:nil]) return @"";
    auto out=[NSMutableString new];
    for(VNRecognizedTextObservation *observation in request.results) {
        VNRecognizedText *line=[observation topCandidates:1].firstObject;
        if(line.confidence<0.35f || !line.string.length) continue;
        if(out.length) [out appendString:@"\n"];
        [out appendString:line.string];
        if(out.length>=(movie?1024u:8192u)) break;
    }
    return [out copy];
}

// OCR supplements Qwen's own visual input. The system recognizer can wait
// on language assets. Bound that wait and retain at most one preview if it stalls.
static inline NSString *recognize(CGImageRef image,bool movie,const Cancel &cancel){
    static dispatch_semaphore_t slot=dispatch_semaphore_create(1);
    if(dispatch_semaphore_wait(slot,DISPATCH_TIME_NOW)) return @"";
    auto ready=dispatch_semaphore_create(0);
    __block NSString *result=@"";
    id retained=(__bridge id)image;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        @autoreleasepool {
            @try { result=recognizeText((__bridge CGImageRef)retained,movie); }
            @catch(NSException *) { result=@""; }
            dispatch_semaphore_signal(ready);
            dispatch_semaphore_signal(slot);
        }
    });
    for(int i=0;i<(movie?12:40);i++){
        check(cancel);
        if(!dispatch_semaphore_wait(ready,dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC))) return result;
    }
    return @"";
}
static inline Frame prepare(CGImageRef image,double seconds,bool movie,const Cancel &cancel){
    check(cancel);
    double w=CGImageGetWidth(image),h=CGImageGetHeight(image);
    if(!(w>0 && h>0) || w*h>4096*4096) throw std::runtime_error("Invalid media preview size.");
    Frame frame;
    frame.seconds=seconds;
    // Maximize the fitted image within the visual token budget. White margins
    // preserve the aspect ratio and flatten transparent screenshots.
    unsigned limit=movie?48:144,edge=movie?16:24;
    double scale=0;
    for(unsigned x=1;x<=edge;x++){
        unsigned y=std::min(edge,limit/x);
        scale=std::max(scale,std::min(x*32/w,y*32/h));
    }
    frame.width=32*unsigned(std::ceil(w*scale/32-1e-8));
    frame.height=32*unsigned(std::ceil(h*scale/32-1e-8));
    size_t pixels=frame.width*frame.height;
    std::vector<unsigned char> rgba(4*pixels,255);
    auto space=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    auto ctx=CGBitmapContextCreate(rgba.data(),frame.width,frame.height,8,frame.width*4,space,
        CGBitmapInfo(kCGImageAlphaNoneSkipLast)|kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if(!ctx) throw std::runtime_error("Could not resize the attachment.");
    CGContextSetInterpolationQuality(ctx,kCGInterpolationHigh);
    CGContextDrawImage(ctx,CGRectMake((frame.width-w*scale)/2,(frame.height-h*scale)/2,w*scale,h*scale),image);
    CGContextRelease(ctx);
    frame.rgb.resize(3*pixels);
    for(size_t i=0;i<pixels;i++) std::copy_n(&rgba[4*i],3,&frame.rgb[3*i]);
    check(cancel);
    frame.ocr=recognize(image,movie,cancel);
    check(cancel);
    return frame;
}
static inline Frame photo(NSData *data,const Cancel &cancel) {
    if(!data.length || data.length>imageBytes) throw std::runtime_error("Choose an image up to 96 MiB.");
    NSDictionary *options=@{(__bridge NSString *)kCGImageSourceShouldCache:@NO,
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@2560};
    auto settings=(__bridge CFDictionaryRef)options;
    id owner=CFBridgingRelease(CGImageSourceCreateWithData((__bridge CFDataRef)data,settings));
    auto source=(__bridge CGImageSourceRef)owner;
    NSString *type=source?(__bridge NSString *)CGImageSourceGetType(source):nil;
    if(!type || ![@[@"public.png",@"public.jpeg",@"public.heic",@"public.heif",@"public.avif",
                   @"com.compuserve.gif",@"public.tiff",@"com.microsoft.bmp",@"org.webmproject.webp",
                   @"public.webp"] containsObject:type]) throw std::runtime_error("Unsupported image format.");
    NSDictionary *props=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source,0,settings));
    double w=[props[(__bridge NSString *)kCGImagePropertyPixelWidth] doubleValue];
    double h=[props[(__bridge NSString *)kCGImagePropertyPixelHeight] doubleValue];
    if(!(w>0 && h>0 && w<=24000 && h<=24000 && w*h<=64000000))
        throw std::runtime_error("Use an image up to 64 megapixels and 24,000 pixels per side.");
    check(cancel);
    id preview=CFBridgingRelease(CGImageSourceCreateThumbnailAtIndex(source,0,settings));
    if(!preview) throw std::runtime_error("Could not read this image.");
    return prepare((__bridge CGImageRef)preview,0,false,cancel);
}
static inline std::vector<Frame> video(NSURL *file,const Cancel &cancel) {
    auto asset=[AVURLAsset URLAssetWithURL:file options:@{
        AVURLAssetReferenceRestrictionsKey:@(AVAssetReferenceRestrictionForbidAll),
        AVURLAssetShouldSupportAliasDataReferencesKey:@NO}];
    bool hasVideo=false;
    for(AVAssetTrack *track in asset.tracks) if([track.mediaType isEqual:AVMediaTypeVideo]){
        CGSize size=track.naturalSize;
        if(!(size.width>0 && size.height>0 && size.width<=8192 && size.height<=8192 &&
             size.width*size.height<=36000000)) throw std::runtime_error("Use a video up to 8K.");
        hasVideo=true;
    }
    double duration=CMTimeGetSeconds(asset.duration);
    if(!hasVideo || !std::isfinite(duration) || duration<=0)
        throw std::runtime_error("No playable video track was found.");
    auto generator=[AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
    generator.appliesPreferredTrackTransform=YES;
    generator.maximumSize=CGSizeMake(1280,1280);
    generator.requestedTimeToleranceBefore=generator.requestedTimeToleranceAfter=kCMTimeZero;
    std::vector<Frame> frames;
    const unsigned count=duration<5?4:6;
    for(unsigned i=0;i<count;++i) @autoreleasepool {
        check(cancel);
        auto ready=dispatch_semaphore_create(0);
        __block id picture=nil;
        __block double seconds=0;
        auto time=CMTimeMakeWithSeconds(duration*(i+0.5)/count,60000);
        [generator generateCGImageAsynchronouslyForTime:time completionHandler:^(CGImageRef result,CMTime actual,NSError *){
            picture=(__bridge id)result;
            seconds=CMTimeGetSeconds(actual);
            dispatch_semaphore_signal(ready);
        }];
        for(unsigned wait=0;dispatch_semaphore_wait(ready,dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC));++wait){
            if((cancel && cancel()) || wait>=399){
                [generator cancelAllCGImageGeneration];
                throw std::runtime_error(wait>=399?"Video decoding timed out.":"Attachment cancelled.");
            }
        }
        if(picture && std::isfinite(seconds) && (frames.empty() || seconds>frames.back().seconds))
            frames.push_back(prepare((__bridge CGImageRef)picture,seconds,true,cancel));
    }
    if(frames.empty()) throw std::runtime_error("Could not decode video frames.");
    return frames;
}
} // namespace media

static inline std::vector<Frame> readMedia(NSURL *file,NSData *pastedImage,bool movie,
                                          const std::function<bool()> &cancel) {
    media::check(cancel);
    if(!pastedImage || movie) media::local(file,movie);
    if(movie) return media::video(file,cancel);
    NSData *data=pastedImage?:[NSData dataWithContentsOfURL:file options:NSDataReadingMappedIfSafe error:nil];
    std::vector<Frame> out;
    out.push_back(media::photo(data,cancel));
    return out;
}
} // namespace qfiles
