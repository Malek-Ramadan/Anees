#pragma once
@implementation LocalChat (Attachments)
- (void)fileError:(NSString *)message {
    status.stringValue=message;
    status.toolTip=message;
    if(!running && (pendingFiles.count || !input.string.length)){
        webPreview.hidden=NO;
        previewHeight.constant=24;
        webPreview.stringValue=message;
        webPreview.textColor=NSColor.systemOrangeColor;
        webPreview.toolTip=message;
    }
    NSBeep();
}
- (void)removeFile:(NSButton *)sender {
    if(running || sender.tag<0 || NSUInteger(sender.tag)>=pendingFiles.count) return;
    NSMutableArray *next=[pendingFiles mutableCopy];
    [next removeObjectAtIndex:sender.tag];
    pendingFiles=[next copy];
    status.stringValue=pendingFiles.count?@"Ready to send":@"Attachment removed";
    status.toolTip=nil;
    [self refreshFiles];
    [window makeFirstResponder:input];
}
- (void)refreshFiles {
    for(NSView *v in fileBar.arrangedSubviews) [v removeFromSuperview];
    NSUInteger i=0;
    for(QwenAttachment *f in pendingFiles){
        auto ext=f.url.pathExtension;
        NSString *symbol=qfiles::isVideo(ext)?@"film":(f.image || qfiles::isImage(ext))?@"photo":@"doc.text";
        auto image=[NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil]];
        image.contentTintColor=NSColor.controlAccentColor;
        auto title=label(f.name,12,NSFontWeightMedium,NSColor.labelColor);
        title.lineBreakMode=NSLineBreakByTruncatingMiddle;
        [title setContentCompressionResistancePriority:240 forOrientation:NSLayoutConstraintOrientationHorizontal];
        auto close=[NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"xmark.circle.fill" accessibilityDescription:nil]
            target:self action:@selector(removeFile:)];
        close.bordered=NO;
        close.contentTintColor=NSColor.secondaryLabelColor;
        close.enabled=!running;
        close.tag=i++;
        close.toolTip=[@"Remove " stringByAppendingString:f.name];
        close.accessibilityLabel=close.toolTip;
        auto group=[NSStackView stackViewWithViews:@[image,title,close]];
        group.orientation=NSUserInterfaceLayoutOrientationHorizontal;
        group.alignment=NSLayoutAttributeCenterY;
        group.spacing=6;
        group.edgeInsets=NSEdgeInsetsMake(4,9,4,7);
        group.wantsLayer=YES;
        group.layer.cornerRadius=9;
        group.layer.backgroundColor=[NSColor.controlAccentColor colorWithAlphaComponent:.11].CGColor;
        group.toolTip=f.name;
        [group.widthAnchor constraintLessThanOrEqualToConstant:pendingFiles.count>3?152:205].active=YES;
        [fileBar addArrangedSubview:group];
    }
    fileBar.hidden=!pendingFiles.count;
    barHeight.constant=pendingFiles.count?34:0;
    attach.enabled=!running && pendingFiles.count<qfiles::maxFiles;
    attach.toolTip=!modelConfig.qwen()?@"Attach a local text document, PDF or Office file (⌘O).":
        @"Attach files (⌘O), drag them into the editor or paste a screenshot. Processing stays on this Mac.";
    attach.hidden=running;
    webMenu.hidden=running || pendingFiles.count;
    webMenu.enabled=!webMenu.hidden;
    [self previewWeb];
}
- (BOOL)checkFileTypes:(NSArray<QwenAttachment *> *)files {
    if(!modelConfig.qwen()) for(QwenAttachment *file in files){
        if(file.image || !qfiles::isDocument(file.url.pathExtension.lowercaseString)){
            [self fileError:[NSString stringWithFormat:@"%s chats accept text documents. Choose Qwen4 for images and videos.",modelConfig.name()]];
            return NO;
        }
    }
    return YES;
}
- (BOOL)addFiles:(NSArray<QwenAttachment *> *)files {
    if(running) {NSBeep();return NO;}
    if(!files.count || ![self checkFileTypes:files]) return NO;
    auto all=[NSMutableArray arrayWithArray:pendingFiles?:@[]];
    for(QwenAttachment *f in files){
        BOOL duplicate=NO;
        for(QwenAttachment *prev in all) if(f.url && [prev.url isEqual:f.url]) duplicate=YES;
        if(!duplicate) [all addObject:f];
    }
    if(all.count>qfiles::maxFiles){
        [self fileError:@"Attach up to four files at a time."];
        return NO;
    }
    pendingFiles=[all copy];
    [self refreshFiles];
    status.stringValue=@"Ready to send";
    status.toolTip=nil;
    [window makeFirstResponder:input];
    return YES;
}
- (BOOL)addURLs:(NSArray<NSURL *> *)urls {
    auto files=[NSMutableArray new];
    for(NSURL *url in urls){
        auto file=qfiles::item(url);
        if(!file){
            [self fileError:@"Unsupported file. Choose images, videos, PDF, Office documents, text or code."];
            return NO;
        }
        [files addObject:file];
    }
    return [self addFiles:files];
}
- (void)pickFiles:(id)sender {
    if(!attach.enabled) return;
    NSOpenPanel *panel=[NSOpenPanel openPanel];
    panel.allowsMultipleSelection=YES;
    panel.canChooseFiles=YES;
    panel.canChooseDirectories=NO;
    panel.resolvesAliases=NO;
    panel.prompt=@"Attach";
    panel.message=!modelConfig.qwen()?@"Choose up to four local PDFs, Office documents, text or code files.":
        @"Choose up to four local files. Images, videos with speech, PDFs, Office documents, text and code are supported.";
    [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse result){
        if(result==NSModalResponseOK) [self addURLs:panel.URLs];
    }];
}
- (BOOL)receivePasteboard:(NSPasteboard *)pb {
    if(running){NSBeep();return YES;}
    if([pb availableTypeFromArray:@[NSPasteboardTypeFileURL]]){
        NSArray *urls=[pb readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
        if(urls.count) [self addURLs:urls];
        else [self fileError:@"Could not paste a local file. Use Attach to choose it."];
        return YES;
    }
    auto type=[pb availableTypeFromArray:@[NSPasteboardTypePNG,NSPasteboardTypeTIFF]];
    if(!type) return NO;
    auto f=qfiles::pasted([pb dataForType:type]);
    if(f) [self addFiles:@[f]];
    else [self fileError:@"Paste an image up to 96 MiB."];
    return YES;
}
- (void)setupFiles {
    attach=button(@"Attach",self,@selector(pickFiles:));
    attach.image=[NSImage imageWithSystemSymbolName:@"paperclip" accessibilityDescription:nil];
    attach.imagePosition=NSImageLeading;
    fileBar=[NSStackView new];
    fileBar.alignment=NSLayoutAttributeCenterY;
    fileBar.orientation=NSUserInterfaceLayoutOrientationHorizontal;
    fileBar.spacing=6;
    fileBar.hidden=YES;
    barHeight=[fileBar.heightAnchor constraintEqualToConstant:0];
    __weak LocalChat *weakSelf=self;
    ((PromptText *)input).attachPasteboard=^BOOL(NSPasteboard *pb){return [weakSelf receivePasteboard:pb];};
    NSMutableArray *types=[input.registeredDraggedTypes mutableCopy]?:[NSMutableArray new];
    [types addObjectsFromArray:@[NSPasteboardTypeFileURL,NSPasteboardTypePNG,NSPasteboardTypeTIFF]];
    [input registerForDraggedTypes:types];
}
@end
