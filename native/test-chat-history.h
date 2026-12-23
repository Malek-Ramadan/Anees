#pragma once
// Isolate the entire check, including its second process, from user data and preferences.
static NSURL *testChatDirectory(NSString *key){
    if(![[NSUUID alloc] initWithUUIDString:key]) return nil;
    NSString *directory=[@"qwen-history-test-" stringByAppendingString:key];
    return [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:directory isDirectory:YES];
}
@implementation LocalChat (ChatHistoryChecks)
- (BOOL)testSend:(NSString *)message {
    // Make the model's one-word checks reproducible across launches.
    greedyForChecks=YES;
    input.string=message;
    [self submit:nil];
    double deadline=now()+75;
    while(running && now()<deadline)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.03]];
    return !running && !historyDirty && session && engine->parked &&
           committedTokens.length==session->tokens.size()*sizeof(int) &&
           !memcmp(committedTokens.bytes,session->tokens.data(),committedTokens.length);
}
- (BOOL)checkMemory {
    historyDirectory=testChatDirectory(NSUUID.UUID.UUIDString);
    if(!historyDirectory || ![self connectHistory]) return NO;
    NSString *suite=[@"local.qwen4.test." stringByAppendingString:NSUUID.UUID.UUIDString];
    memorySettings=[[NSUserDefaults alloc] initWithSuiteName:suite];
    BOOL ok=NO;
    @try {
        [webMenu selectItemAtIndex:NSInteger(qweb::Mode::Search)];
        NSString *fact=@"My lighthouse codeword is Marigold.";
        input.string=[@"Please remember that " stringByAppendingString:fact];
        [self previewWeb];
        if(![webPreview.stringValue containsString:@"Save to memory on send"]) return NO;
        [self submit:nil];
        if(running || engine || committedTokens.length || input.string.length || !chatID || historyDirty ||
           ![transcript.current.body containsString:@"Saved to memory"]) return NO;
        auto hits=MemoryStore(historyDirectory).recall(@"lighthouse");
        if(hits.size()!=1 || ![hits.front().content isEqual:fact]) return NO;
        NSString *receipt=chatID;
        [self reset:nil];
        [self toggleMemory:nil];
        memorySettings=[[NSUserDefaults alloc] initWithSuiteName:suite];
        if([self memoryEnabled] || ![memoryButton.title isEqual:@"Memory Off"]) return NO;
        NSString *blocked=@"Remember https://example.org/lotus";
        input.string=blocked;
        [self previewWeb];
        [self submit:nil];
        if(running || engine || ![input.string isEqual:blocked] || ![webPreview.stringValue containsString:@"Memory is off"] ||
           !MemoryStore(historyDirectory).recall(@"lotus").empty()) return NO;
        [webMenu selectItemAtIndex:NSInteger(qweb::Mode::Offline)];
        NSString *probe=@"Reply with just the word lighthouse.";
        if(![self testSend:probe] || [status.stringValue containsString:@"Used saved memories"]) return NO;
        auto plain=tokenizer->turn(probe.UTF8String,true,false);
        if(session->tokens.size()<plain.size() || !std::equal(plain.begin(),plain.end(),session->tokens.begin())) return NO;
        [self toggleMemory:nil];
        if(![self memoryEnabled] || ![self openIdentifier:receipt] || committedTokens.length ||
           ![transcript.current.body containsString:@"Saved to memory"]) return NO;
        [self reset:nil];
        NSString *question=@"What is my lighthouse codeword? Reply only with that word.";
        if(![self testSend:question] || ![transcript.current.prompt isEqual:question] ||
           ![transcript.current.body localizedCaseInsensitiveContainsString:@"Marigold"] ||
           ![status.stringValue containsString:@"Used saved memories"]){
            NSLog(@"Memory check failed: %@ / %@",status.stringValue,transcript.current.body);
            return NO;
        }
        if(!memoryPrefix(historyDirectory,question,*tokenizer,32760,false).empty()) return NO;
        if(MemoryStore(historyDirectory).forget_all()!=1 ||
           !memoryPrefix(historyDirectory,question,*tokenizer,0,false).empty()) return NO;
        ok=[history list:nil].count==3;
    } @finally {
        [memorySettings removePersistentDomainForName:suite];
        memorySettings=nil;
        history=nil;
        [NSFileManager.defaultManager removeItemAtURL:historyDirectory error:nil];
        historyDirectory=nil;
    }
    return ok;
}
- (BOOL)writeHistoryTest:(NSString *)key {
    historyDirectory=testChatDirectory(key);
    if(!historyDirectory || ![self connectHistory] || [history list:nil].count) return NO;
    if(![self testSend:@"Repeat the word apricot. Reply with just the word."] ||
       ![transcript.current.body localizedCaseInsensitiveContainsString:@"apricot"]){
        NSLog(@"History writer failed: %@ / %@",status.stringValue,transcript.current.body);
        return NO;
    }
    return chatRevision>=2 && [history list:nil].count==1;
}
- (BOOL)readHistoryTest:(NSURL *)directory {
    historyDirectory=directory;
    [self restoreSelection:nil];
    if(!history || !chatID || !committedTokens.length || engine || tokenizer || session ||
       !copy.enabled || think.enabled || ![chat.string localizedCaseInsensitiveContainsString:@"apricot"]) return NO;
    NSString *first=chatID;
    NSData *original=committedTokens;
    if(![self testSend:@"Which fruit did you just name? Reply only with the name again."] ||
       ![transcript.current.body localizedCaseInsensitiveContainsString:@"apricot"] ||
       committedTokens.length<original.length ||
       ![[committedTokens subdataWithRange:NSMakeRange(0,original.length)] isEqual:original]){
        NSLog(@"History follow-up failed: %@ / %@",status.stringValue,transcript.current.body);
        return NO;
    }
    NSDictionary *record=[history load:first error:nil];
    if([record[@"turns"] count]!=2 || ![record[@"tokens"] isEqual:committedTokens]) return NO;
    NSLog(@"A fresh process recalled the first chat and continued its exact token history.");

    input.string=@"An unsent draft";
    [self reset:nil];
    if(engine || session || committedTokens || chatID || input.string.length || chat.string.length || !think.enabled) return NO;
    [think performClick:nil];
    if(![reasoningMenu selectItemWithTag:4096]) return NO;
    [transcript begin:@"A second topic\n\nwith details" thinking:YES];
    [transcript push:@"A test thought" endsThinking:NO];
    running=YES;
    [self checkpoint:YES];
    NSDictionary *partial=[history load:chatID error:nil];
    if([partial[@"tokens"] length] || ![[partial[@"turns"] lastObject][@"notice"] containsString:@"Interrupted"]) return NO;
    running=NO;
    [transcript push:@"" endsThinking:YES];
    [transcript push:@"**Hello** مرحبًا" endsThinking:NO];
    [transcript finish:@"Stopped."];
    historyDirty=YES;
    if(![self saveIfNeeded] || [history list:nil].count!=2) return NO;
    NSString *second=chatID;
    if(![self openIdentifier:first] || ![input.string isEqual:@"An unsent draft"] || think.enabled ||
       [chat.string containsString:@"Hello"] || ![committedTokens isEqual:record[@"tokens"]]) return NO;
    if(![self openIdentifier:second] || think.state!=NSControlStateValueOn || reasoningMenu.selectedTag!=4096 ||
       input.string.length || ![chat.string containsString:@"Stopped."] || [chat.string containsString:@"**Hello**"] ||
       ![chat.string containsString:@"Hello"] || ![chat.string containsString:@"مرحبًا"] ||
       ![transcript.current.source hasPrefix:@"**Hello**"] || [chat.string containsString:@"A test thought"]) return NO;
    NSRange pos=[chat.string rangeOfString:@"Show reasoning"];
    if(pos.location==NSNotFound) return NO;
    [chat clickedOnLink:@"qwen:thought" atIndex:pos.location];
    if(![chat.string containsString:@"A test thought"]) return NO;
    if(![self renameRecord:[history load:second error:nil] title:@"Examples in two languages"] ||
       ![[history load:second error:nil][@"title"] isEqual:@"Examples in two languages"]) return NO;
    NSLog(@"Checked New chat, drafts, interrupted turns, Markdown, disclosure, settings and rename.");

    auto panel=[QwenHistoryPanel new];
    __block NSString *chosen=nil;
    panel.openChat=^(NSDictionary *row){chosen=row[@"id"];};
    [panel showRows:[history list:nil] current:second];
    auto panelWindow=[[NSWindow alloc] initWithContentRect:panel.view.bounds styleMask:NSWindowStyleMaskBorderless
                      backing:NSBackingStoreBuffered defer:NO];
    panelWindow.contentView=panel.view;
    panelWindow.backgroundColor=NSColor.windowBackgroundColor;
    panel.view.wantsLayer=YES;
    panel.view.layer.backgroundColor=NSColor.windowBackgroundColor.CGColor;
    [panel.view layoutSubtreeIfNeeded];
    [panel.view displayIfNeeded];
    auto bitmap=[panel.view bitmapImageRepForCachingDisplayInRect:panel.view.bounds];
    [panel.view cacheDisplayInRect:panel.view.bounds toBitmapImageRep:bitmap];
    auto png=[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if(![png writeToFile:@"build-native/history-preview.png" atomically:YES]) return NO;
    NSSearchField *search=nil;
    for(NSView *v in panel.view.subviews) if([v isKindOfClass:NSSearchField.class]) search=(NSSearchField *)v;
    if(!search || chosen) return NO;
    search.stringValue=@"APRICOT";
    [panel controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:search]];
    if(chosen || ![panel control:search textView:input doCommandBySelector:@selector(insertNewline:)] || ![chosen isEqual:first]) return NO;
    QwenHistory *other=[[QwenHistory alloc] initWithDirectory:directory error:nil];
    NSMutableDictionary *concurrent=[[other load:second error:nil] mutableCopy];
    concurrent[@"title"]=@"Change in another window";
    if(![other save:concurrent error:nil]) return NO;
    historyDirty=YES;
    if(![self saveIfNeeded] || [chatID isEqual:second] || ![[history load:second error:nil][@"title"] isEqual:concurrent[@"title"]] ||
       [history list:nil].count!=3 || ![self deleteRecord:[history load:chatID error:nil]] || chatID || chat.string.length) return NO;
    [self restoreSelection:first];
    if(![chatID isEqual:first] || ![self deleteRecord:[history load:second error:nil]] ||
       ![chatID isEqual:first] || [history list:nil].count!=1) return NO;
    NSLog(@"Checked search, conflict handling, reopening and deletion, with isolated history.");
    return YES;
}
- (BOOL)checkHistory {
    NSString *key=NSUUID.UUID.UUIDString;
    NSURL *directory=testChatDirectory(key);
    if(![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:NO
                                               attributes:@{NSFilePosixPermissions:@(0700)} error:nil]) return NO;
    BOOL ok=NO;
    @try {
        auto writer=[NSTask new];
        writer.executableURL=NSBundle.mainBundle.executableURL;
        writer.arguments=@[@"--write-history-test",key];
        if([writer launchAndReturnError:nil]){
            [writer waitUntilExit];
            if(!writer.terminationStatus) ok=[self readHistoryTest:directory];
        }
    } @finally {
        history=nil;
        [NSFileManager.defaultManager removeItemAtURL:directory error:nil];
    }
    return ok;
}
@end
