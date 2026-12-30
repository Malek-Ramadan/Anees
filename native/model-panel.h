#pragma once
#include <signal.h>

// Each bundle remembers its own choice. Settings saved before the model
// picker used the same quantization keys and always referred to Qwen4.
static constexpr Quant panelFormats[]={Quant::Q4,Quant::IQ3,Quant::IQ2};
// Gemma is small enough to stay loaded, which avoids replaying the chat.
static ModelConfig gemmaChoice(){
    ModelConfig value{defaultQuant,LoadMode::Core,ModelFamily::Gemma};
    if(!value.fits(NSProcessInfo.processInfo.physicalMemory)) value.mode=LoadMode::Hybrid;
    return value;
}
static ModelConfig savedModel(NSUserDefaults *defaults){
    NSDictionary *saved=[defaults dictionaryForKey:@"AneesModel"];
    ModelConfig config;
    if([saved[@"family"] isEqual:@"muse"]) config.family=ModelFamily::Muse;
    if([saved[@"family"] isEqual:@"gemma"]) config.family=ModelFamily::Gemma;
    for(auto q:panelFormats) if([saved[@"quant"] isEqual:@(quantName(q))]) config.quant=q;
    if([saved[@"load"] isEqual:@"core"]) config.mode=LoadMode::Core;
    if([saved[@"load"] isEqual:@"full"]) config.mode=LoadMode::Full;
    return config;
}
static void saveModel(NSUserDefaults *defaults,ModelConfig config){
    NSString *mode=config.streamed()?@"hybrid":config.mode==LoadMode::Core?@"core":@"full";
    [defaults setObject:@{@"family":config.gemma()?@"gemma":config.muse()?@"muse":@"qwen",
                          @"quant":@(quantName(config.quant)),@"load":mode} forKey:@"AneesModel"];
}

// Transfers belong to the app, not to a settings sheet. Only the main
// thread accesses this state, including after the original sheet closes.
struct ModelDownload {
    NSTask *task=nil;
    NSString *error=nil;
};
static ModelDownload &modelDownload(ModelConfig value){
    static std::unordered_map<int,ModelDownload> downloads;
    return downloads[value.gemma()?-1:int(value.quant)];
}
// Files that the installers can fetch. The language model comes last.
static vector<q4::FileInfo> downloadFiles(ModelConfig value){
    if(value.gemma()) return {gemmaDraft,gemmaVision,gemmaModel};
    if(value.muse()) return {value.museFile().file};
    return {};
}
static bool missingModelFile(ModelConfig value){
    struct stat st;
    for(const auto &file:downloadFiles(value)) if(lstat(file.path,&st)<0 && errno==ENOENT) return true;
    return false;
}
static bool modelDownloading(ModelConfig value){
    if(modelDownload(value).task) return true;
    // Another Anees edition or a terminal may own the installer's lock.
    auto lock=[@(downloadFiles(value).back().path) stringByAppendingString:@".lock"];
    struct stat st;
    if(lstat(lock.fileSystemRepresentation,&st) || !S_ISREG(st.st_mode) || st.st_size>32) return false;
    NSInteger pid=[NSString stringWithContentsOfFile:lock encoding:NSASCIIStringEncoding error:nil].integerValue;
    return pid>1 && pid<=INT_MAX && (!kill(pid_t(pid),0) || errno==EPERM);
}
static NSString *modelDownloadError(int code){
    switch(code){
        case 0: case 3: return nil; // Installed or another process owns the transfer.
        case 4: return @"Free space for the download plus 5 GiB, then try again.";
        case 5: return @"File verification failed. Try downloading again.";
        case 6: return @"Check the existing model or partial file in the models folder.";
        default: return @"Download interrupted. Check your connection and folder permissions.";
    }
}
static NSTask *modelInstaller(ModelConfig value){
    auto script=[NSBundle.mainBundle pathForResource:value.gemma()?@"download-gemma":@"download-muse" ofType:@"sh"];
    if(!script || value.qwen()) return nil;
    auto task=[NSTask new];
    task.executableURL=[NSURL fileURLWithPath:@"/bin/bash"];
    task.arguments=value.gemma()?@[script]:@[script,@(value.museFile().key)];
    task.environment=@{@"PATH":@"/usr/bin:/bin:/usr/sbin:/sbin"};
    task.standardInput=task.standardOutput=task.standardError=NSFileHandle.fileHandleWithNullDevice;
    return task;
}

@interface AneesModelPanel : NSPanel
- (instancetype)initWithConfig:(ModelConfig)config loaded:(BOOL)loaded;
- (ModelConfig)selection;
@end

@implementation AneesModelPanel {
    NSSegmentedControl *model,*format;
    NSButton *modes[3],*apply,*cancel,*download;
    NSProgressIndicator *progress;
    NSTimer *poll;
    NSTextField *estimates[3],*details[3],*note,*modelDetail,*formatDetail;
    NSString *problem;
    ModelConfig initial;
    Quant quant;
    BOOL alreadyLoaded;
}
- (instancetype)initWithConfig:(ModelConfig)config loaded:(BOOL)loaded {
    constexpr CGFloat width=506,height=500;
    if(!(self=[super initWithContentRect:NSMakeRect(0,0,width,height) styleMask:NSWindowStyleMaskTitled
                                backing:NSBackingStoreBuffered defer:NO])) return nil;
    initial=config; alreadyLoaded=loaded; quant=config.quant;
    self.releasedWhenClosed=NO;
    self.title=@"Model Settings";
    auto place=[&](NSView *view,CGFloat x,CGFloat y,CGFloat w,CGFloat h){
        view.frame=NSMakeRect(x,height-y-h,w,h);
        [self.contentView addSubview:view];
    };
    auto secondary=NSColor.secondaryLabelColor;
    auto heading=[&](NSString *s,CGFloat y){
        place(label(s,13,NSFontWeightSemibold,NSColor.labelColor),24,y,width-48,18);
    };
    heading(@"Model",16);
    NSString *ram=[NSString stringWithFormat:@"%.0f GiB unified memory on this Mac",
        NSProcessInfo.processInfo.physicalMemory/double(ModelConfig::GiB)];
    auto ramLabel=label(ram,12,NSFontWeightRegular,secondary);
    ramLabel.alignment=NSTextAlignmentRight;
    place(ramLabel,108,17,width-132,18);
    ModelConfig qwen,muse,gemma;
    muse.family=ModelFamily::Muse;
    gemma.family=ModelFamily::Gemma;
    model=[NSSegmentedControl segmentedControlWithLabels:@[@(qwen.name()),@(muse.name()),@(gemma.name())]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(changeModel:)];
    model.segmentDistribution=NSSegmentDistributionFillEqually;
    model.controlSize=NSControlSizeLarge;
    model.accessibilityLabel=@"Model";
    [model setTag:NSInteger(ModelFamily::Qwen) forSegment:0];
    [model setTag:NSInteger(ModelFamily::Muse) forSegment:1];
    [model setTag:NSInteger(ModelFamily::Gemma) forSegment:2];
    [model selectSegmentWithTag:NSInteger(config.family)];
    place(model,21,37,width-42,34);
    modelDetail=label(@"",12,NSFontWeightRegular,secondary);
    place(modelDetail,24,74,width-48,18);
    heading(@"Quantization",104);
    format=[NSSegmentedControl new];
    format.trackingMode=NSSegmentSwitchTrackingSelectOne;
    format.target=self;
    format.action=@selector(changeFormat:);
    format.segmentDistribution=NSSegmentDistributionFillEqually;
    format.controlSize=NSControlSizeLarge;
    format.accessibilityLabel=@"Quantization";
    place(format,21,125,width-42,34);
    formatDetail=label(@"",12,NSFontWeightRegular,secondary);
    place(formatDetail,24,162,width-48,18);
    heading(@"Loading",192);
    for(int i=0;i<3;++i){
        CGFloat y=217+54*i;
        modes[i]=[NSButton radioButtonWithTitle:@(modeName(LoadMode(i))) target:self action:@selector(changeMode:)];
        modes[i].state=i==int(config.mode)?NSControlStateValueOn:NSControlStateValueOff;
        place(modes[i],24,y,175,20);
        estimates[i]=label(@"",12,NSFontWeightMedium,secondary);
        estimates[i].alignment=NSTextAlignmentRight;
        place(estimates[i],198,y+2,width-222,18);
        details[i]=label(@"",12,NSFontWeightRegular,secondary);
        place(details[i],44,y+21,width-68,18);
    }
    auto line=[NSBox new];
    line.boxType=NSBoxSeparator;
    place(line,24,381,width-48,1);
    note=[NSTextField wrappingLabelWithString:@""];
    note.font=[NSFont systemFontOfSize:12];
    place(note,24,393,width-48,50);
    download=button(@"Download",self,@selector(startDownload:));
    place(download,22,446,190,36);
    progress=[NSProgressIndicator new];
    progress.indeterminate=NO;
    progress.maxValue=1;
    progress.accessibilityLabel=@"Model download progress";
    place(progress,24,455,width-258,18);
    cancel=button(@"Cancel",self,@selector(closeSheet:));
    cancel.keyEquivalent=@"\e";
    apply=button(@"Apply",self,@selector(closeSheet:));
    apply.keyEquivalent=@"\r";
    place(cancel,width-212,446,92,36);
    place(apply,width-114,446,94,36);
    [self changeModel:nil];
    return self;
}
- (ModelConfig)selection {
    ModelConfig value;
    if(model.selectedSegment>=0) value.family=ModelFamily([model tagForSegment:model.selectedSegment]);
    value.quant=quant;
    for(int i=0;i<3;++i) if(modes[i].state==NSControlStateValueOn) value.mode=LoadMode(i);
    return value;
}
- (void)changeModel:(id)sender {
    auto value=[self selection];
    // Start a switch to Gemma with its faster loading mode.
    if(sender && value.gemma() && !initial.gemma())
        for(int i=0;i<3;++i) modes[i].state=i==int(gemmaChoice().mode)?NSControlStateValueOn:NSControlStateValueOff;
    modelDetail.stringValue=value.family==initial.family?
        @"Changing quantization or loading keeps your current chat.":
        @"Switching models starts a new chat. Saved chats stay in History.";
    model.accessibilityHelp=modelDetail.stringValue;
    // Gemma has one format. Remember the Qwen4 or Muse choice meanwhile.
    format.segmentCount=value.gemma()?1:NSInteger(std::size(panelFormats));
    for(NSInteger i=0;i<format.segmentCount;++i){
        if(!value.gemma()) value.quant=panelFormats[i];
        [format setTag:NSInteger(value.quant) forSegment:i];
        if(value.gemma()){
            [format setLabel:@"QAT Q4_K_XL · 4-bit" forSegment:i];
            continue;
        }
        int bits=value.quant==Quant::Q4?4:value.quant==Quant::IQ3?3:2;
        [format setLabel:[NSString stringWithFormat:@"%s · %d-bit",value.formatName(),bits] forSegment:i];
    }
    [format selectSegmentWithTag:NSInteger(quant)];
    NSArray *help=value.gemma()?
        @[@"Read weights as needed. Release them after each reply.",
          @"Keep the network ready. Read the per-layer embeddings from SSD.",
          @"Preload all weights, including the per-layer embeddings."]:
        value.muse()?
        @[@"Read weights as needed. Release them after each reply.",
          @"Preload the layers. Read embeddings and output weights as needed.",
          @"Preload all weights, including embeddings and output weights."]:
        @[@"Stream experts from SSD and cache frequently used weights.",
          @"Preload the core and draft. Read the Engram table from SSD.",
          @"Preload all weights, including the Engram table."];
    for(int i=0;i<3;++i){
        modes[i].accessibilityHelp=help[i];
        details[i].stringValue=help[i];
    }
    [self changeFormat:nil];
}
- (void)changeFormat:(id)sender {
    if(sender && format.selectedSegment>=0) quant=Quant([format tagForSegment:format.selectedSegment]);
    auto value=[self selection];
    formatDetail.stringValue=value.gemma()?@"Voice and Copilot can see the screen. In chat, Gemma reads text and documents.":
        value.muse()?@"Muse reads text and documents. Choose Qwen4 for images and video.":
        value.quant==Quant::Q4?@"Routed experts use Q4_K for all three projections.":
        value.quant==Quant::IQ3?@"Routed experts use IQ3_XXS for gate and up, and IQ3_S for down.":
        @"Routed experts use IQ2_XS for gate and up, and IQ3_XXS for down.";
    format.accessibilityHelp=formatDetail.stringValue;
    bool missing=missingModelFile(value);
    problem=nil;
    try {value.verifyFiles();}
    catch(const std::exception &e){problem=[NSString stringWithUTF8String:e.what()];}
    [poll invalidate];
    poll=nil;
    if(problem && missing){
        __weak AneesModelPanel *owner=self;
        poll=[NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer){
            AneesModelPanel *panel=owner;
            if(!panel) [timer invalidate];
            else if(missingModelFile(panel.selection)) [panel showDownload];
            else [panel changeFormat:nil]; // Verify the finished file before enabling Apply.
        }];
    }
    estimates[0].stringValue=value.gemma()?@"Lowest memory use":@"Recommended";
    for(int i=1;i<3;++i){
        ModelConfig option{value.quant,LoadMode(i),value.family};
        modes[i].enabled=option.fits(NSProcessInfo.processInfo.physicalMemory);
        const double gib=option.preloadBytes()/double(ModelConfig::GiB);
        estimates[i].stringValue=modes[i].enabled?
            [NSString stringWithFormat:value.gemma() && i==1?@"Recommended  ·  %.1f GiB":@"%.1f GiB",gib]:
            [NSString stringWithFormat:@"%.1f GiB  ·  needs %.0f GiB installed",gib,ceil(gib+4)];
        modes[i].toolTip=estimates[i].stringValue;
        if(!modes[i].enabled && modes[i].state==NSControlStateValueOn){
            modes[i].state=NSControlStateValueOff;
            modes[0].state=NSControlStateValueOn;
        }
    }
    [self changeMode:nil];
}
- (void)changeMode:(id)sender {
    auto value=[self selection];
    apply.enabled=!problem;
    if(poll){[self showDownload];return;}
    download.hidden=progress.hidden=YES;
    cancel.title=@"Cancel";
    note.textColor=problem?NSColor.systemOrangeColor:NSColor.secondaryLabelColor;
    if(problem) note.stringValue=problem;
    else if(value.streamed())
        note.stringValue=@"Hybrid releases weights after each reply. Anees loads the selected model when you send a message.";
    else if(alreadyLoaded && initial.family==value.family && initial.mode==value.mode && (value.gemma() || initial.quant==value.quant))
        note.stringValue=@"Weights are already loaded for this chat. Switch to Hybrid or start a new chat to release them.";
    else {
        HotBudget vm;
        vm.update(true,0);
        const double need=value.requiredAvailable()/double(ModelConfig::GiB);
        if(vm.level!=1 || vm.headroom<value.requiredAvailable()){
            note.textColor=NSColor.systemOrangeColor;
            note.stringValue=[NSString stringWithFormat:@"Loading needs %.1f GiB available and normal memory pressure. About %.1f GiB is available now. Close other apps before sending or use Hybrid.",
                              need,vm.headroom/double(ModelConfig::GiB)];
        }else note.stringValue=[NSString stringWithFormat:@"Loading needs %.1f GiB available. Preloaded weights stay in memory between replies in this chat.",need];
    }
    note.toolTip=note.stringValue;
}
- (void)showDownload {
    auto value=[self selection];
    auto &state=modelDownload(value);
    unsigned long long bytes=0,size=0;
    for(const auto &file:downloadFiles(value)){
        auto manager=NSFileManager.defaultManager;
        auto part=[@(file.path) stringByAppendingString:@".part"];
        bytes+=[manager attributesOfItemAtPath:@(file.path) error:nil].fileSize?:
               [manager attributesOfItemAtPath:part error:nil].fileSize;
        size+=file.size;
    }
    double total=size/1e9,fraction=std::min(bytes/double(size),1.0);
    bool active=modelDownloading(value);
    download.hidden=active;
    progress.hidden=!active;
    cancel.title=active?@"Close":@"Cancel";
    note.textColor=NSColor.secondaryLabelColor;
    if(active){
        state.error=nil;
        progress.doubleValue=fraction;
        note.stringValue=[NSString stringWithFormat:@"%@   ·   %.1f%% of %.1f GB   ·   Hugging Face\nYou can close settings and keep chatting.",
            bytes>=size?@"Verifying file…":@"Downloading…",100*fraction,total];
    }else{
        download.title=bytes>=size?@"Verify file":bytes?@"Resume download":
                       [NSString stringWithFormat:@"Download · %.1f GB",total];
        NSString *status=bytes?[NSString stringWithFormat:@"%.1f%% of %.1f GB",100*fraction,total]:
                               [NSString stringWithFormat:@"%.1f GB",total];
        if(state.error) note.textColor=NSColor.systemOrangeColor;
        note.stringValue=[NSString stringWithFormat:@"%s %s   ·   %@   ·   Hugging Face\n%@",
            value.name(),value.formatName(),status,state.error?:@"Anees checks the file before you can apply this setting."];
    }
    note.toolTip=note.stringValue;
}
- (void)startDownload:(NSButton *)sender {
    auto value=[self selection];
    if(sender!=download || !poll || !missingModelFile(value) || modelDownloading(value)) return;
    auto &state=modelDownload(value);
    auto task=modelInstaller(value);
    task.terminationHandler=^(NSTask *finished){
        dispatch_async(dispatch_get_main_queue(),^{
            auto &transfer=modelDownload(value);
            transfer.task=nil;
            transfer.error=modelDownloadError(finished.terminationReason==NSTaskTerminationReasonExit?
                                             finished.terminationStatus:1);
        });
    };
    NSError *error=nil;
    if([task launchAndReturnError:&error]) state.task=task;
    else state.error=error.localizedDescription?:@"The model installer is missing. Rebuild Anees.";
    [self showDownload];
}
- (void)closeSheet:(NSButton *)sender {
    if(sender==apply && !apply.enabled) return;
    [poll invalidate];
    [self.sheetParent endSheet:self returnCode:sender==apply?NSModalResponseOK:NSModalResponseCancel];
}
@end
