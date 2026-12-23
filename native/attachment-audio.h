#pragma once
#include "attachment-media.h"
#import <CoreMedia/CoreMedia.h>
#include <memory>
#include <type_traits>

namespace qfiles::audio {
enum class Track { Missing, Present };

// Load just the audio track list. An empty result is meaningful only when
// AVFoundation successfully inspected the container.
static inline AVAssetTrack *soundtrack(AVURLAsset *asset,const media::Cancel &cancel){
    auto ready=dispatch_semaphore_create(0);
    __block NSArray<AVAssetTrack *> *tracks=nil;
    [asset loadTracksWithMediaType:AVMediaTypeAudio completionHandler:^(NSArray<AVAssetTrack *> *list,NSError *error){
        if(!error) tracks=list;
        dispatch_semaphore_signal(ready);
    }];
    for(unsigned i=0;dispatch_semaphore_wait(ready,dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC));++i){
        if((cancel && cancel()) || i>=399){
            [asset cancelLoading];
            throw std::runtime_error(i>=399?"Reading audio tracks timed out.":"Attachment cancelled.");
        }
    }
    media::check(cancel);
    if(!tracks) throw std::runtime_error("Could not inspect the movie’s audio tracks.");
    // A movie can have alternate language tracks. Avoid mixing them together.
    for(AVAssetTrack *track in tracks) if(track.enabled) return track;
    return tracks.firstObject;
}

// Deliver 16 kHz mono PCM synchronously. The receiver borrows each block
// until it returns. Neither long recordings nor slow receivers queue samples.
inline Track decode(NSURL *url,const std::function<bool()> &cancel,
                    const std::function<void(const float *,size_t)> &receive){
    media::check(cancel);
    media::local(url,true);
    if(!receive) throw std::runtime_error("Missing audio receiver.");
    @try {
        auto asset=[AVURLAsset URLAssetWithURL:url options:@{
            AVURLAssetReferenceRestrictionsKey:@(AVAssetReferenceRestrictionForbidAll),
            AVURLAssetShouldSupportAliasDataReferencesKey:@NO}];
        if(!asset) throw std::runtime_error("Could not open the movie.");
        auto track=soundtrack(asset,cancel);
        if(!track) return Track::Missing;
        auto reader=[[AVAssetReader alloc] initWithAsset:asset error:nil];
        auto output=[[AVAssetReaderTrackOutput alloc] initWithTrack:track outputSettings:@{
            AVFormatIDKey:@(kAudioFormatLinearPCM), AVSampleRateKey:@16000,
            AVNumberOfChannelsKey:@1, AVLinearPCMBitDepthKey:@32,
            AVLinearPCMIsFloatKey:@YES, AVLinearPCMIsBigEndianKey:@NO,
            AVLinearPCMIsNonInterleaved:@NO}];
        if(!reader || !output || ![reader canAddOutput:output])
            throw std::runtime_error("Unsupported movie audio track.");
        output.alwaysCopiesSampleData=NO;
        [reader addOutput:output];
        if(![reader startReading]) throw std::runtime_error("Could not start decoding movie audio.");
        struct Stop {
            AVAssetReader *reader;
            ~Stop(){if(reader.status==AVAssetReaderStatusReading) [reader cancelReading];}
        } stop{reader};
        bool delivered=false;
        constexpr size_t block=4096;
        float pcm[block];
        for(;;) @autoreleasepool {
            media::check(cancel);
            std::unique_ptr<std::remove_pointer_t<CMSampleBufferRef>,decltype(&CFRelease)>
                sample([output copyNextSampleBuffer],CFRelease);
            if(!sample) break;
            auto count=CMSampleBufferGetNumSamples(sample.get());
            if(!count) continue; // marker-only buffer
            auto format=CMSampleBufferGetFormatDescription(sample.get());
            auto info=format?CMAudioFormatDescriptionGetStreamBasicDescription(format):nullptr;
            auto data=CMSampleBufferGetDataBuffer(sample.get());
            if(!info || info->mFormatID!=kAudioFormatLinearPCM ||
               !(info->mFormatFlags&kAudioFormatFlagIsFloat) || (info->mFormatFlags&kAudioFormatFlagIsBigEndian) ||
               info->mSampleRate!=16000 || info->mChannelsPerFrame!=1 || info->mBitsPerChannel!=32 ||
               info->mBytesPerFrame!=sizeof(float) || !data || count<0 ||
               size_t(count)>CMBlockBufferGetDataLength(data)/sizeof(float))
                throw std::runtime_error("Invalid decoded movie audio.");
            // Core Media can supply a discontiguous or unaligned block.
            for(size_t offset=0;offset<size_t(count);){
                media::check(cancel);
                size_t n=std::min(block,size_t(count)-offset);
                if(CMBlockBufferCopyDataBytes(data,offset*sizeof(float),n*sizeof(float),pcm))
                    throw std::runtime_error("Could not read decoded movie audio.");
                for(size_t i=0;i<n;i++) if(!std::isfinite(pcm[i]))
                    throw std::runtime_error("Invalid movie audio samples.");
                receive(pcm,n);
                offset+=n;
                delivered=true;
            }
        }
        media::check(cancel);
        if(!delivered || reader.status!=AVAssetReaderStatusCompleted)
            throw std::runtime_error("Could not decode the movie’s audio track.");
        return Track::Present;
    } @catch(NSException *) {
        throw std::runtime_error("Could not read the movie’s audio track.");
    }
}
}
