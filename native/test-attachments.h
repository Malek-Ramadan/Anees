#pragma once
// Use synthetic inputs, a private pasteboard and a disposable database.
@implementation LocalChat (AttachmentChecks)
- (BOOL)checkFiles {
    auto check=[](bool ok,const char *msg){ if(!ok) throw std::runtime_error(msg); };
    check(!historyDirectory && !rememberSelection && !engine,"Unexpected test setup");
    historyDirectory=testChatDirectory(NSUUID.UUID.UUIDString);
    auto pb=[NSPasteboard pasteboardWithUniqueName];
    @try {
        check([self connectHistory] && ![history list:nil].count,"Opening disposable history");
        auto fixtures=[NSURL fileURLWithPath:@"native/fixtures" isDirectory:YES].absoluteURL;
        auto url=[&](NSString *name){return [fixtures URLByAppendingPathComponent:name];};
        auto editor=(PromptText *)input;
        [webMenu selectItemAtIndex:1];
        check(attach.enabled && [input.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL],"Attach control");
        check(!qfiles::item(url(@"archive.zip")) && !qfiles::item([NSURL URLWithString:@"https://example.org/file.png"]),"Unsupported files");
        [pb setData:[NSData dataWithContentsOfURL:url(@"picture.png")] forType:NSPasteboardTypePNG];
        check([editor hasFiles:pb] && editor.attachPasteboard(pb) && pendingFiles.count==1 && !webMenu.enabled &&
              [webPreview.stringValue containsString:@"Web off"],"Pasting an image");
        [pb clearContents];
        check([pb writeObjects:@[url(@"clip.mp4")]],"Writing a local URL");
        check([editor hasFiles:pb] && editor.attachPasteboard(pb),"Video pasteboard handler");
        check(fileBar.arrangedSubviews.count==2 &&
              [webPreview.stringValue containsString:@"local speech transcription"],"Attaching a video URL");
        NSStackView *chip=(NSStackView *)fileBar.arrangedSubviews.lastObject;
        [(NSButton *)chip.arrangedSubviews.lastObject performClick:nil];
        check(pendingFiles.count==1 && pendingFiles.firstObject.image && fileBar.arrangedSubviews.count==1,"Removing video");
        check([self addURLs:@[url(@"document.docx"),url(@"note.txt"),url(@"report.pdf")]] &&
              !attach.enabled && fileBar.arrangedSubviews.count==4 && !webMenu.enabled,"Selecting three documents");
        NSString *question=@"List the four code words with their numbers. No other text.";
        input.string=question;
        [window setContentSize:NSMakeSize(680,510)];
        [think performClick:nil];
        auto root=window.contentView;
        root.layer.backgroundColor=NSColor.windowBackgroundColor.CGColor;
        [root layoutSubtreeIfNeeded];
        [root displayIfNeeded];
        auto rep=[root bitmapImageRepForCachingDisplayInRect:root.bounds];
        [root cacheDisplayInRect:root.bounds toBitmapImageRep:rep];
        auto png=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        check([png writeToFile:@"build-native/attachments-preview.png" atomically:YES],"Saving test preview");
        [think performClick:nil];
        auto sendTest=[&](NSString *message){
            input.string=message;
            [self submit:nil];
            double deadline=now()+210;
            while(running && now()<deadline)
                [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.03]];
            NSLog(@"%@ / %@",status.stringValue,transcript.current.body);
            check(!running && !historyDirty && engine && engine->parked && session && committedTokens.length &&
                  !transcript.current.sources.count && committedVisuals.count==1,"Reply or saved context");
        };
        Options o; o.greedy=true; o.timings=false; o.limit=128;
        engine=std::make_unique<Engine>(o.ctx,true);
        tokenizer=std::make_unique<Tokenizer>(coreInfo.path);
        session=std::make_unique<Session>(*engine,*tokenizer,o);
        sendTest(question);
        for(NSString *code in @[@"MANGO",@"4827",@"RIVER",@"9264",@"ORBIT",@"3185",@"CEDAR",@"7351"])
            check([transcript.current.body localizedCaseInsensitiveContainsString:code],"Missing attachment code");
        check([transcript.current.prompt containsString:@"report.pdf"] && ![transcript.current.prompt containsString:fixtures.path] &&
              !pendingFiles.count && fileBar.hidden && webMenu.enabled && attach.enabled,"Committed attachments");
        auto identifier=chatID;
        auto saved=committedVisuals;
        [self addURLs:@[url(@"note.txt")]];
        [self reset:nil];
        check(!pendingFiles.count && !engine && !committedVisuals,"New chat should be empty");
        check([self openIdentifier:identifier] && pendingFiles.count==1 && [saved isEqual:committedVisuals],"Restoring file context and draft");
        chip=(NSStackView *)fileBar.arrangedSubviews.lastObject;
        [(NSButton *)chip.arrangedSubviews.lastObject performClick:nil];
        [webMenu selectItemAtIndex:NSInteger(qweb::Mode::Offline)];
        sendTest(@"What color and shape were in the picture? Reply with two words.");
        check([transcript.current.body localizedCaseInsensitiveContainsString:@"green"] &&
              [transcript.current.body localizedCaseInsensitiveContainsString:@"triangle"],"Reopening visual context");
        auto prior=committedTokens;
        auto previous=transcript.current;
        auto cached=session.get();
        for(bool stop:{false,true}){
            check([self addURLs:@[url(stop?@"clip.mp4":@"missing.txt")]],"Preparing failed attachment");
            input.string=@"Keep this draft.";
            [self submit:nil];
            if(stop) [self submit:nil];
            double deadline=now()+10;
            while(running && now()<deadline)
                [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.03]];
            check(!running && previous==transcript.current && committedTokens==prior && session.get()==cached &&
                  [input.string isEqual:@"Keep this draft."] && pendingFiles.count==1 && !webMenu.enabled &&
                  (stop?[status.stringValue isEqual:@"Stopped"]:[status.stringValue containsString:@"document"]),
                  "Cancelling or rejecting attachments must preserve the draft and prior session");
            chip=(NSStackView *)fileBar.arrangedSubviews.lastObject;
            [(NSButton *)chip.arrangedSubviews.lastObject performClick:nil];
        }
        NSLog(@"Checked mixed files, visual replay, local-only requests, missing documents and cancellation.");
        return YES;
    } @finally {
        [pb releaseGlobally];
        history=nil;
        [NSFileManager.defaultManager removeItemAtURL:historyDirectory error:nil];
    }
}
- (BOOL)checkSpeech {
    auto check=[](bool ok,const char *msg){if(!ok) throw std::runtime_error(msg);};
    check(!historyDirectory && !rememberSelection && !engine,"Test isolation");
    auto local=[](NSString *name){return [NSURL fileURLWithPath:name].absoluteURL;};
    auto speechStatus=[&](NSString *path){
        return qfiles::transcribe(local(path),[]{return false;},[](NSString *){}).label;
    };
    check([speechStatus(@"native/fixtures/clip.mp4") isEqual:@"no audio track"],"Missing track");
    check([speechStatus(@"build-native/test-speech/silent.mp4") isEqual:@"silent audio track"],"Silent track");
    check([speechStatus(@"build-native/test-speech/tone.mp4") containsString:@"no clear speech"],"Non-verbal audio");
    auto movie=local(@"build-native/test-speech/voice.mp4");
    int calls=0;
    bool cancelled=false;
    try {qfiles::transcribe(movie,[&]{return ++calls>1;},[](NSString *){});}
    catch(const q4::Cancelled &){cancelled=true;}
    check(cancelled,"Speech helper cancellation");
    NSLog(@"Checked absent, silent and non-verbal soundtracks and cancellation.");
    [webMenu selectItemAtIndex:1];
    check([self addURLs:@[movie]] && !webMenu.enabled,"Video privacy");
    Options o; o.greedy=true; o.timings=false; o.limit=64;
    engine=std::make_unique<Engine>(o.ctx,true);
    tokenizer=std::make_unique<Tokenizer>(coreInfo.path);
    session=std::make_unique<Session>(*engine,*tokenizer,o);
    input.string=@"What does the speaker say? Quote just the first short line from the speech.";
    [self submit:nil];
    double deadline=now()+210;
    while(running && now()<deadline)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.03]];
    auto reply=transcript.current;
    check(!running && !reply.sources.count && committedVisuals.count && engine && engine->parked &&
          [reply.prompt containsString:@"speech transcribed"] &&
          [reply.spoken localizedCaseInsensitiveContainsString:@"country"] && reply.body.length,"Multimodal generation");
    check([reply.body localizedCaseInsensitiveContainsString:@"country"] ||
          [reply.body localizedCaseInsensitiveContainsString:@"american"],"Qwen did not use the speech");
    auto rows=[transcript snapshotWithPendingNotice:nil];
    [transcript restore:rows];
    NSRange toggle=[chat.string rangeOfString:@"Show transcript"];
    check(toggle.location!=NSNotFound && [transcript.current.spoken isEqual:reply.spoken],"Restoring transcript");
    [chat clickedOnLink:@"qwen:speech" atIndex:toggle.location];
    check([chat.string containsString:reply.spoken],"Expanding transcript");
    NSRange copyPos=[chat.string rangeOfString:@"Copy transcript"];
    check(copyPos.location!=NSNotFound && [[chat.textStorage attribute:markdown::codeSource atIndex:copyPos.location
                          effectiveRange:nil] isEqual:reply.spoken],"Transcript copy payload");
    [chat clickedOnLink:@"qwen:speech" atIndex:toggle.location];
    check(![chat.string containsString:reply.spoken],"Collapsing transcript");
    NSLog(@"Verified spoken content reached Qwen, including UI restore, disclosure and copy payload.");
    return YES;
}
@end
