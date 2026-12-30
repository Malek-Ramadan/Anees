// Native Mac chat. Inference runs on one serial queue, never on the UI thread.
#import <Cocoa/Cocoa.h>
#import <AVFoundation/AVFoundation.h>
#import <AneesVoiceKit/AneesVoiceKit-Swift.h>
@class AVMacVoiceProvider;
#include "chat.h"
#include "gemma.h"
#include "transcript.h"
#include "history.h"
#include "history-panel.h"
#include "web-research.h"
#include "anees-wiki.h"
#include "wiki-panel.h"
#include "attachments.h"
#include <atomic>
#include <libproc.h>
#include <memory>
using namespace q4;

static NSString *numberOfTokens(NSUInteger count) {
    return [NSNumberFormatter localizedStringFromNumber:@(count) numberStyle:NSNumberFormatterDecimalStyle];
}

static NSTextField *label(NSString *text, CGFloat size, NSFontWeight weight, NSColor *color) {
    NSTextField *v=[NSTextField labelWithString:text];
    v.font=[NSFont systemFontOfSize:size weight:weight];
    v.textColor=color;
    return v;
}
@interface PromptText : NSTextView
@property(nonatomic,copy) BOOL (^attachPasteboard)(NSPasteboard *);
@end
@implementation PromptText
- (BOOL)hasFiles:(NSPasteboard *)pb {
    return self.attachPasteboard && [pb availableTypeFromArray:@[NSPasteboardTypeFileURL,NSPasteboardTypePNG,NSPasteboardTypeTIFF]]!=nil;
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if(item.action==@selector(paste:) && [self hasFiles:NSPasteboard.generalPasteboard]) return YES;
    return [super validateMenuItem:item];
}
- (void)paste:(id)sender {
    auto pb=NSPasteboard.generalPasteboard;
    if([self hasFiles:pb] && self.attachPasteboard(pb)) return;
    [super paste:sender];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)drag {
    return [self hasFiles:drag.draggingPasteboard]?NSDragOperationCopy:[super draggingEntered:drag];
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)drag {
    return [self hasFiles:drag.draggingPasteboard]?NSDragOperationCopy:[super draggingUpdated:drag];
}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)drag {
    return [self hasFiles:drag.draggingPasteboard] || [super prepareForDragOperation:drag];
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)drag {
    if([self hasFiles:drag.draggingPasteboard]) return self.attachPasteboard(drag.draggingPasteboard);
    return [super performDragOperation:drag];
}
- (void)drawRect:(NSRect)rect {
    [super drawRect:rect];
    if(!self.string.length)
        [@"Type a message, paste a screenshot or drop files…" drawAtPoint:NSMakePoint(19,12)
            withAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:15],
                             NSForegroundColorAttributeName:NSColor.placeholderTextColor}];
}
- (void)didChangeText {
    [super didChangeText];
    self.needsDisplay=YES;
}
@end

static NSScrollView *area(BOOL editable) {
    auto scroll=editable?[PromptText scrollableTextView]:[NSTextView scrollableTextView];
    NSTextView *v=(NSTextView *)scroll.documentView;
    v.editable=editable;
    v.richText=!editable;
    v.allowsUndo=editable;
    v.automaticQuoteSubstitutionEnabled=NO;
    v.automaticDashSubstitutionEnabled=NO;
    v.automaticTextReplacementEnabled=NO;
    v.font=[NSFont systemFontOfSize:15];
    v.textContainerInset=NSMakeSize(14,12);
    scroll.hasHorizontalScroller=NO;
    scroll.hasVerticalScroller=YES;
    scroll.autohidesScrollers=YES;
    scroll.borderType=NSNoBorder;
    scroll.wantsLayer=YES;
    scroll.layer.cornerRadius=14;
    scroll.layer.borderWidth=editable?1.2:0.6;
    scroll.layer.borderColor=(editable?[NSColor.systemBlueColor colorWithAlphaComponent:.46]:NSColor.separatorColor).CGColor;
    return scroll;
}
static NSButton *button(NSString *title,id target,SEL action){
    NSButton *b=[NSButton buttonWithTitle:title target:target action:action];
    b.controlSize=NSControlSizeLarge;
    return b;
}
#include "model-panel.h"

@interface LocalChat : NSObject <NSApplicationDelegate,NSWindowDelegate,NSTextViewDelegate,NSMenuItemValidation> {
    NSWindow *window;
    NSPanel *voicePanel;
    AneesVoiceSession *voiceSession;
    AVMacVoiceProvider *voiceProvider;
    BOOL quitAfterVoice;
    int voiceLock;
    NSButton *voiceButton;
    NSMenuItem *cacheItem;
    NSButton *modelButton;
    ModelConfig modelConfig;
    dispatch_source_t pressureMonitor;
    NSTextView *chat,*input;
    NSTextField *status,*usage,*memoryHint;
    NSButton *send,*clear,*copy,*exportButton,*think,*answerNowButton,*historyButton;
    NSPopUpButton *reasoningMenu,*webMenu,*memoryButton;
    NSUserDefaults *memorySettings;
    NSTextField *webPreview;
    NSLayoutConstraint *previewHeight;
    NSProgressIndicator *spinner;
    NSStackView *welcome;
    NSButton *attach;
    NSStackView *fileBar;
    NSLayoutConstraint *barHeight;
    NSArray<QwenAttachment *> *pendingFiles;
    NSMutableDictionary<NSString *,NSArray<QwenAttachment *> *> *fileDrafts;
    NSArray *committedVisuals;
    dispatch_queue_t queue;
    BOOL running,greedyForChecks,releaseAfterReply;
    Transcript *transcript;
    AneesWikiPanel *wikiPanel;
    QwenHistory *history;
    NSURL *historyDirectory;
    NSPopover *historyPopover;
    NSString *chatID,*chatTitle;
    NSInteger chatRevision;
    NSData *committedTokens;
    NSMutableDictionary<NSString *,NSString *> *drafts;
    BOOL rememberSelection,historyDirty,quitAfterReply,savedCopy;
    NSTimeInterval lastCheckpoint;
    std::atomic_bool stopped,answerRequested;
    std::unique_ptr<Engine> engine;
    std::unique_ptr<Tokenizer> tokenizer;
    std::unique_ptr<ChatSession> session;
}
- (void)setup;
- (NSView *)chatContent;
- (void)updateUsage:(NSUInteger)count;
- (void)updateThinkControls:(id)sender;
- (void)previewWeb;
- (void)refreshModel;
@end

#include "attachment-ui.h"
#include "chat-history.h"
#include "chat-memory.h"
@interface LocalChat (Voice)
- (void)openVoice:(id)sender;
- (void)endVoice:(id)sender;
- (void)finishVoice;
- (BOOL)checkVoice;
- (BOOL)checkVoiceVision:(NSString *)family;
- (BOOL)checkVoiceLive:(NSString *)identifier;
@end

@implementation LocalChat
- (NSView *)chatContent {return window.contentView;}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)a {return YES;}
- (void)windowWillClose:(NSNotification *)notification {
    if(notification.object==window) { [self endVoice:nil]; [wikiPanel close]; }
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    if(voiceSession){
        quitAfterVoice=YES;
        [self endVoice:nil];
        return NSTerminateLater;
    }
    if(running){
        quitAfterReply=YES;
        [self submit:nil];
        return NSTerminateLater;
    }
    return [self readyToQuit]?NSTerminateNow:NSTerminateCancel;
}
- (void)updateThinkControls:(id)sender {
    reasoningMenu.hidden=running || think.state!=NSControlStateValueOn;
}
- (qweb::Mode)webMode {
    return static_cast<qweb::Mode>(webMenu.indexOfSelectedItem);
}
- (void)selectWebMode:(id)sender {
    if(rememberSelection) [NSUserDefaults.standardUserDefaults setInteger:webMenu.indexOfSelectedItem forKey:@"QwenWebMode"];
    [self previewWeb];
}
- (void)textDidChange:(NSNotification *)note {
    if(note.object==input) [self previewWeb];
}
- (void)openWikiTopic:(NSString *)topic {
    if(!wikiPanel) wikiPanel=[AneesWikiPanel new];
    [wikiPanel showTopic:topic];
}
- (void)showWiki:(id)sender {
    [self openWikiTopic:nil];
}
- (BOOL)useWiki:(NSString *)text {
    if(pendingFiles.count) return NO;
    NSString *trimmed=[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if(![trimmed.lowercaseString hasPrefix:@"/wiki"] && qexport::detectRequest(text).active()) return NO;
    return qwiki::requested(text,[self webMode],transcript.current.wiki.count>0);
}
- (void)previewWeb {
    NSString *line=@"",*tip=nil;
    NSColor *ink=NSColor.secondaryLabelColor;
    if(!running && (input.string.length || pendingFiles.count)){
        NSString *fact=q4::memoryRequest(input.string);
        auto exportReq=fact?qexport::Request{}:qexport::detectRequest(input.string);
        BOOL wiki=!fact && [self useWiki:input.string];
        auto plan=(fact || pendingFiles.count || wiki)?qweb::Plan{}:qweb::plan(input.string,[self webMode]);
        if(fact){
            line=[self memoryPreview:fact];
            if(![self memoryEnabled] || pendingFiles.count) ink=NSColor.systemOrangeColor;
        }else if(pendingFiles.count){
            BOOL movie=NO;
            for(QwenAttachment *f in pendingFiles) if(qfiles::isVideo(f.url.pathExtension)) movie=YES;
            line=movie?@"Local files  ·  Video frames + local speech transcription  ·  Web off":@"Local files  ·  Web off  ·  Extracted content saved in this chat";
            if(exportReq.active()) line=[line stringByAppendingFormat:@"  ·  %@",qexport::previewLabel(exportReq)];
            if(!modelConfig.qwen()) for(QwenAttachment *f in pendingFiles){
                if(f.image || !qfiles::isDocument(f.url.pathExtension.lowercaseString)){
                    line=[NSString stringWithFormat:@"Choose Qwen4 for images and videos, or remove them to use %s.",modelConfig.name()];
                    ink=NSColor.systemOrangeColor;
                    break;
                }
            }
            tip=@"Only this Mac processes attachments. Chat history retains file names, text and visual features. Videos use sampled frames and automatic speech transcripts when available. Long transcripts and documents may be excerpted.";
        }else if(wiki){
            line=@"Anees Wiki  ·  No web request";
            tip=@"Uses the documentation bundled with this app. Browse it under Help → Anees Wiki.";
            ink=NSColor.linkColor;
        }else if(!plan.error.empty()){
            line=@"Web blocked  ·  Use a short public topic, a public HTTPS link or Offline";
            tip=qweb::reader::fromBytes(plan.error);
            ink=NSColor.systemOrangeColor;
        }else if(!plan.query.empty()){
            line=[@"Search on send  ·  " stringByAppendingString:qweb::reader::fromBytes(plan.query)];
            if(exportReq.active()) line=[line stringByAppendingFormat:@"  ·  %@",qexport::previewLabel(exportReq)];
            tip=@"Only the displayed search terms go to search services. Result pages are opened automatically.";
            ink=NSColor.linkColor;
        }else if(!plan.urls.empty()){
            NSMutableArray *urls=[NSMutableArray new];
            for(auto &u:plan.urls) [urls addObject:qweb::reader::fromBytes(u)];
            line=[@"Read on send  ·  " stringByAppendingString:[urls componentsJoinedByString:@"  ·  "]];
            if(exportReq.active()) line=[line stringByAppendingFormat:@"  ·  %@",qexport::previewLabel(exportReq)];
            tip=@"The app will request these links directly, without a search.";
            ink=NSColor.linkColor;
        }else if(exportReq.active()){
            line=[qexport::previewLabel(exportReq) stringByAppendingString:@"  ·  Local on this Mac"];
            tip=@"Anees will build the requested file natively on this Mac and attach Save As, Open and Finder actions below the reply.";
            ink=NSColor.linkColor;
        }else line=@"Local answer  ·  No web request";
    }
    webPreview.stringValue=line;
    webPreview.textColor=ink;
    webPreview.toolTip=tip?[NSString stringWithFormat:@"%@\n%@",line,tip]:line;
    previewHeight.constant=line.length?24:0;
    webPreview.hidden=!line.length;
}
- (void)updateUsage:(NSUInteger)count {
    usage.stringValue=[NSString stringWithFormat:@"%@ / 32,768 tokens",numberOfTokens(count)];
}
- (void)prepareDraft:(NSArray<NSString *> *)args {
    // Only populate the editor. Opening a draft never starts inference.
    for(NSUInteger i=1;i<args.count;++i){
        if([args[i] isEqual:@"--think"]) think.state=NSControlStateValueOn;
        else if([args[i] isEqual:@"--prefill"] && i+1<args.count){
            input.string=args[++i];
            input.selectedRange=NSMakeRange(input.string.length,0);
        }
    }
    [self updateThinkControls:nil];
    [self previewWeb];
}
- (void)applicationDidBecomeActive:(NSNotification *)n {
    // The other Mac build may have changed the shared setting.
    [self refreshMemoryControl];
    [self previewWeb];
}
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    memorySettings=[[NSUserDefaults alloc] initWithSuiteName:@"local.qwen4.m4.memory"];
    modelConfig=savedModel(NSUserDefaults.standardUserDefaults);
    [self setup];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(voiceSessionUnavailable:)
        name:NSWorkspaceSessionDidResignActiveNotification object:nil];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(voiceSessionUnavailable:)
        name:NSWorkspaceWillSleepNotification object:nil];
    pressureMonitor=dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE,0,
        DISPATCH_MEMORYPRESSURE_WARN|DISPATCH_MEMORYPRESSURE_CRITICAL,dispatch_get_main_queue());
    __weak LocalChat *owner=self;
    dispatch_source_set_event_handler(pressureMonitor,^{[owner releaseIdleWeights];});
    dispatch_resume(pressureMonitor);
    NSArray *args=NSProcessInfo.processInfo.arguments;
    NSURL *support=[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    rememberSelection=YES;
    NSInteger mode=[NSUserDefaults.standardUserDefaults integerForKey:@"QwenWebMode"];
#ifdef QWEN_Q4
    // Respect the existing app's Offline selection on first launch.
    if(![NSUserDefaults.standardUserDefaults objectForKey:@"QwenWebMode"]){
        NSDictionary *previous=[NSUserDefaults.standardUserDefaults persistentDomainForName:@"local.qwen4.m4.chat.streaming"];
        mode=[previous[@"QwenWebMode"] integerValue];
    }
#endif
    if(mode>=0 && mode<webMenu.numberOfItems) [webMenu selectItemAtIndex:mode];
    // Both Anees builds share the original chat and memory databases.
    historyDirectory=[support URLByAppendingPathComponent:@"Qwen4 Local" isDirectory:YES];
    if([args containsObject:@"--prefill"] || [args containsObject:@"--think"]) [self prepareDraft:args];
    else [self restoreSelection:[NSUserDefaults.standardUserDefaults stringForKey:QwenLastChat]];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activate];
    [AneesGlobalHotkeyBridge registerDefault:^{
        LocalChat *strongOwner=owner;
        if(!strongOwner) return;
        if(strongOwner->voiceSession) [strongOwner->voiceSession handleGlobalHotkey];
        else {
            [NSApp activate];
            [strongOwner->window makeKeyAndOrderFront:nil];
            [strongOwner openVoice:nil];
        }
    }];
}
- (void)applicationWillTerminate:(NSNotification *)notification {
    [AneesGlobalHotkeyBridge unregister];
}
- (void)voiceSessionUnavailable:(NSNotification *)note { [self endVoice:nil]; }
- (void)releaseIdleWeights {
    if(voiceSession){[self endVoice:nil];return;}
    if(running){releaseAfterReply=YES; return;}
    if(!session || !session->loaded()) return;
    session->releaseWeights();
    status.stringValue=@"Weights released under memory pressure";
    status.toolTip=@"Anees will check available memory before reloading. Choose Hybrid to stream from SSD.";
}
- (void)refreshModel {
    NSString *name=@(modelConfig.formatName());
    NSString *mode=modelConfig.streamed()?@"Hybrid":modelConfig.mode==LoadMode::Core?@"Core RAM":@"Full RAM";
    modelButton.title=[NSString stringWithFormat:@"%@ · %@ · %@",modelConfig.gemma()?@"Gemma 4":modelConfig.muse()?@"Muse 1.5":@"Qwen4",name,mode];
    window.title=[NSString stringWithFormat:@"Anees — %s · %@ · %s",modelConfig.name(),name,modeName(modelConfig.mode)];
    modelButton.toolTip=@"Model Settings (⌘,) — Choose a model, quantization and loading mode.";
    modelButton.accessibilityLabel=[@"Model Settings, " stringByAppendingString:modelButton.title];
    cacheItem.hidden=!modelConfig.qwen();
    if(!modelConfig.qwen()) return;
    BOOL q4=modelConfig.quant==Quant::Q4;
    cacheItem.title=q4?@"Adaptive Memory Cache":@"Use Reclaimable Cache";
    const size_t spareBytes=ExpertFormat(modelConfig.quant).perExpert*ExpertCache::layers*SpareBudget::iqSlots;
    cacheItem.toolTip=!modelConfig.streamed()?@"Only Hybrid uses an expert cache.":
        q4?@"Target 5 GB of model buffers and grow toward 8 GB when memory permits. Applies to the next reply.":
        [NSString stringWithFormat:@"Allow up to %.1f MiB of temporary memory for faster replies. Changes apply to the next message.",
            spareBytes/double(HotBudget::MiB)];
}
- (void)applyModel:(ModelConfig)choice {
    if(running || voiceSession) return;
    bool switching=choice.family!=modelConfig.family;
    if(!switching && choice.quant==modelConfig.quant && choice.mode==modelConfig.mode) return;
    // A token ID is only meaningful within its tokenizer family. Leave the
    // old conversation (and any draft) available through History.
    if(switching && (chatID || transcript.current)){
        if(![self saveIfNeeded]) return;
        [self displayRecord:nil];
    }
    session.reset(); tokenizer.reset(); engine.reset();
    modelConfig=choice;
    if(rememberSelection) saveModel(NSUserDefaults.standardUserDefaults,choice);
    [self refreshModel];
    [self refreshFiles];
    status.stringValue=committedTokens.length?@"Chat will reload on the next message":@"Model selected";
    status.toolTip=window.title;
}
- (void)showModelSettings:(id)sender {
    if(running || voiceSession || window.attachedSheet) return;
    [historyPopover close];
    auto sheet=[[AneesModelPanel alloc] initWithConfig:modelConfig loaded:session && session->loaded()];
    [window beginSheet:sheet completionHandler:^(NSModalResponse response){
        if(response==NSModalResponseOK) [self applyModel:sheet.selection];
        [self->window makeFirstResponder:self->input];
    }];
}
- (void)setup {
    voiceLock=-1;
    drafts=[NSMutableDictionary new];
    fileDrafts=[NSMutableDictionary new];
    queue=dispatch_queue_create("local.qwen4.generate",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_UTILITY,0));
    NSMenu *main=[NSMenu new];
    NSMenuItem *app=[main addItemWithTitle:@"" action:nil keyEquivalent:@""];
    app.submenu=[NSMenu new];
    [app.submenu addItemWithTitle:@"Voice…" action:@selector(openVoice:) keyEquivalent:@""].target=self;
    [app.submenu addItemWithTitle:@"Model Settings…" action:@selector(showModelSettings:) keyEquivalent:@","].target=self;
    cacheItem=[app.submenu addItemWithTitle:@"Use Reclaimable Cache" action:@selector(toggleCache:) keyEquivalent:@""];
    cacheItem.target=self;
    cacheItem.state=NSControlStateValueOn;
    [app.submenu addItem:NSMenuItem.separatorItem];
    NSString *appName=[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleName"];
    [app.submenu addItemWithTitle:[@"Quit " stringByAppendingString:appName] action:@selector(terminate:) keyEquivalent:@"q"];
    NSMenuItem *file=[main addItemWithTitle:@"File" action:nil keyEquivalent:@""];
    file.submenu=[[NSMenu alloc] initWithTitle:@"File"];
    [file.submenu addItemWithTitle:@"Attach Files…" action:@selector(pickFiles:) keyEquivalent:@"o"].target=self;
    [file.submenu addItem:NSMenuItem.separatorItem];
    auto expItem=[file.submenu addItemWithTitle:@"Export Reply…" action:@selector(exportReply:) keyEquivalent:@"e"];
    expItem.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift;
    expItem.target=self;
    NSMenuItem *edit=[main addItemWithTitle:@"Edit" action:nil keyEquivalent:@""];
    edit.submenu=[[NSMenu alloc] initWithTitle:@"Edit"];
    for(NSString *action in @[@"Undo",@"Cut",@"Copy",@"Paste",@"Select All"]) {
        NSString *cmd=[action isEqual:@"Select All"]?@"selectAll":action.lowercaseString;
        NSDictionary *keys=@{@"Undo":@"z",@"Cut":@"x",@"Copy":@"c",@"Paste":@"v",@"Select All":@"a"};
        [edit.submenu addItemWithTitle:action action:NSSelectorFromString([cmd stringByAppendingString:@":"]) keyEquivalent:keys[action]];
    }
    [edit.submenu addItem:NSMenuItem.separatorItem];
    auto raw=[edit.submenu addItemWithTitle:@"Copy Markdown" action:@selector(copyMarkdown:) keyEquivalent:@"c"];
    raw.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift;
    raw.target=self;
    [self setupMemory:main];
    NSMenuItem *help=[main addItemWithTitle:@"Help" action:nil keyEquivalent:@""];
    help.submenu=[[NSMenu alloc] initWithTitle:@"Help"];
    [help.submenu addItemWithTitle:@"Anees Wiki" action:@selector(showWiki:) keyEquivalent:@"?"].target=self;
    NSApp.mainMenu=main;
    NSApp.helpMenu=help.submenu;
    window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,830,700)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable|NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    window.minSize=NSMakeSize(680,490);
    window.delegate=self;
    window.releasedWhenClosed=NO;
    NSView *root=window.contentView;
    root.wantsLayer=YES;
    NSColor *secondary=NSColor.secondaryLabelColor;
    NSColor *accent=[NSColor colorWithSRGBRed:.23 green:.48 blue:.86 alpha:1];
    modelButton=[NSButton buttonWithTitle:@"" target:self action:@selector(showModelSettings:)];
    auto title=modelButton;
    title.bordered=NO;
    title.font=[NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    title.image=[NSImage imageWithSystemSymbolName:@"chevron.down" accessibilityDescription:nil];
    title.imagePosition=NSImageTrailing;
    [self refreshModel];
    usage=label(@"0 / 32,768 tokens",12,NSFontWeightMedium,secondary);
    usage.toolTip=@"The reply can use all space left after earlier messages and the current prompt. Reasoning and answers share that space.";
    clear=button(@"New chat",self,@selector(reset:));
    clear.keyEquivalent=@"n";
    clear.toolTip=@"Start a fresh conversation. Previous chats stay in History.";
    historyButton=button(@"History",self,@selector(showHistory:));
    historyButton.image=[NSImage imageWithSystemSymbolName:@"clock.arrow.circlepath" accessibilityDescription:nil];
    historyButton.imagePosition=NSImageLeading;
    historyButton.keyEquivalent=@"h";
    historyButton.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift;
    historyButton.toolTip=@"Find and reopen chats saved on this Mac (⇧⌘H)";
    copy=button(@"Copy reply",self,@selector(copyReply:));
    copy.enabled=NO;
    copy.toolTip=@"Copy the formatted answer. Use ⇧⌘C for the original Markdown.";
    exportButton=[NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"square.and.arrow.up" accessibilityDescription:@"Export reply"]
                                    target:self action:@selector(exportReply:)];
    exportButton.controlSize=NSControlSizeLarge;
    exportButton.enabled=NO;
    exportButton.toolTip=@"Export the latest reply to PDF, DOCX, DOC, XLSX, XLS, PPTX, MD, HTML, RTF, CSV or TXT (⇧⌘E).";
    exportButton.accessibilityLabel=@"Export reply";
    auto log=area(NO); chat=(NSTextView *)log.documentView;
    transcript=[[Transcript alloc] initWithView:chat];
    __weak LocalChat *owner=self;
    transcript.openTopic=^(NSString *topic){[owner openWikiTopic:topic];};
    transcript.saveFile=^(AneesGeneratedFile *f){[owner saveGeneratedFile:f];};
    transcript.openFile=^(AneesGeneratedFile *f){[owner openGeneratedFile:f];};
    transcript.revealFile=^(AneesGeneratedFile *f){[owner revealGeneratedFile:f];};
    auto field=area(YES); input=(NSTextView *)field.documentView;
    input.delegate=self;
    [self setupFiles];
    auto icon=[NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"cpu" accessibilityDescription:@"Local inference"]];
    icon.symbolConfiguration=[NSImageSymbolConfiguration configurationWithPointSize:36 weight:NSFontWeightMedium];
    icon.contentTintColor=accent;
    memoryHint=label(@"",13,NSFontWeightRegular,secondary);
    [self refreshMemoryControl];
    welcome=[NSStackView stackViewWithViews:@[icon,
        label(@"What would you like to work on?",22,NSFontWeightSemibold,NSColor.labelColor),memoryHint]];
    welcome.orientation=NSUserInterfaceLayoutOrientationVertical;
    welcome.alignment=NSLayoutAttributeCenterX;
    welcome.spacing=12;
    status=label(@"Chats saved on this Mac",12,NSFontWeightRegular,secondary);
    status.lineBreakMode=NSLineBreakByTruncatingTail;
    [status setContentCompressionResistancePriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
    webMenu=[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [webMenu setAccessibilityLabel:@"Web access"];
    [webMenu addItemsWithTitles:@[@"Auto web",@"Search web",@"Deep Research",@"Offline"]];
    for(NSMenuItem *item in webMenu.itemArray){
        item.image=[NSImage imageWithSystemSymbolName:[item.title isEqual:@"Offline"]?@"wifi.slash":@"globe" accessibilityDescription:nil];
    }
    [webMenu selectItemAtIndex:0];
    webMenu.target=self;
    webMenu.action=@selector(selectWebMode:);
    webMenu.toolTip=@"Auto looks up timely facts, explicit searches and questions about public software. Choose Search web to request a lookup, Deep Research to compare more pages or Offline to stay local. Check the preview before sending.";
    webPreview=label(@"",12,NSFontWeightMedium,secondary);
    webPreview.lineBreakMode=NSLineBreakByTruncatingTail;
    [webPreview setContentCompressionResistancePriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
    previewHeight=[webPreview.heightAnchor constraintEqualToConstant:0];
    webPreview.hidden=YES;
    think=[NSButton checkboxWithTitle:@"Think" target:self action:@selector(updateThinkControls:)];
    think.toolTip=@"Enable reasoning before the first message. You can change its budget before each reply.";
    reasoningMenu=[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [reasoningMenu setAccessibilityLabel:@"Reasoning budget"];
    reasoningMenu.toolTip=@"Maximum reasoning tokens per reply. Anees can finish sooner. At least as much room is kept for the answer.";
    for(unsigned amount : {256u,512u,1024u,2048u,4096u,8192u}){
        [reasoningMenu addItemWithTitle:[numberOfTokens(amount) stringByAppendingString:@" tokens"]];
        reasoningMenu.lastItem.tag=amount;
    }
    [reasoningMenu addItemWithTitle:@"Half available"];
    reasoningMenu.lastItem.tag=32768;
    [reasoningMenu selectItemWithTag:ReplyBudget::defaultReasoning];
    [self updateThinkControls:nil];
    answerNowButton=button(@"Answer now",self,@selector(requestAnswer:));
    answerNowButton.toolTip=@"End reasoning and start writing the answer using the work so far.";
    answerNowButton.hidden=YES;
    voiceButton=button(@"Voice",self,@selector(openVoice:));
    voiceButton.toolTip=@"Open a private local voice session";
    auto controls=[NSStackView stackViewWithViews:@[voiceButton,attach,webMenu,think,reasoningMenu,answerNowButton]];
    controls.orientation=NSUserInterfaceLayoutOrientationHorizontal;
    controls.alignment=NSLayoutAttributeCenterY;
    controls.spacing=8;
    send=button(@"Send  ⌘↩",self,@selector(submit:));
    send.keyEquivalent=@"\r";
    send.keyEquivalentModifierMask=NSEventModifierFlagCommand;
    send.bezelColor=accent;
    spinner=[NSProgressIndicator new];
    spinner.style=NSProgressIndicatorStyleSpinning;
    spinner.controlSize=NSControlSizeSmall;
    spinner.displayedWhenStopped=NO;
    for(NSView *v in @[title,usage,clear,historyButton,copy,exportButton,memoryButton,log,fileBar,field,webPreview,status,controls,send,spinner,welcome]){
        [root addSubview:v];
        v.translatesAutoresizingMaskIntoConstraints=NO;
    }
    [NSLayoutConstraint activateConstraints:@[
        [title.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:24],
        [title.topAnchor constraintEqualToAnchor:root.topAnchor constant:12],
        [usage.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [usage.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:1],
        [clear.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-20],
        [clear.centerYAnchor constraintEqualToAnchor:title.centerYAnchor constant:8],
        [historyButton.trailingAnchor constraintEqualToAnchor:clear.leadingAnchor constant:-8],
        [historyButton.centerYAnchor constraintEqualToAnchor:clear.centerYAnchor],
        [exportButton.trailingAnchor constraintEqualToAnchor:historyButton.leadingAnchor constant:-8],
        [exportButton.centerYAnchor constraintEqualToAnchor:clear.centerYAnchor],
        [copy.trailingAnchor constraintEqualToAnchor:exportButton.leadingAnchor constant:-6],
        [copy.centerYAnchor constraintEqualToAnchor:clear.centerYAnchor],
        [memoryButton.widthAnchor constraintEqualToConstant:122],
        [memoryButton.trailingAnchor constraintEqualToAnchor:copy.leadingAnchor constant:-8],
        [memoryButton.centerYAnchor constraintEqualToAnchor:clear.centerYAnchor],
        [usage.trailingAnchor constraintLessThanOrEqualToAnchor:memoryButton.leadingAnchor constant:-8],
        [title.trailingAnchor constraintLessThanOrEqualToAnchor:memoryButton.leadingAnchor constant:-8],
        [log.topAnchor constraintEqualToAnchor:usage.bottomAnchor constant:10],
        [log.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:18],
        [log.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-18],
        [welcome.centerXAnchor constraintEqualToAnchor:log.centerXAnchor],
        [welcome.centerYAnchor constraintEqualToAnchor:log.centerYAnchor],
        [fileBar.topAnchor constraintEqualToAnchor:log.bottomAnchor constant:6],
        [fileBar.leadingAnchor constraintEqualToAnchor:log.leadingAnchor],
        [fileBar.trailingAnchor constraintLessThanOrEqualToAnchor:log.trailingAnchor],
        barHeight,
        [field.topAnchor constraintEqualToAnchor:fileBar.bottomAnchor constant:6],
        [field.heightAnchor constraintEqualToConstant:90],
        [field.leadingAnchor constraintEqualToAnchor:log.leadingAnchor],
        [field.trailingAnchor constraintEqualToAnchor:log.trailingAnchor],
        [webPreview.topAnchor constraintEqualToAnchor:field.bottomAnchor constant:4],
        [webPreview.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [webPreview.trailingAnchor constraintEqualToAnchor:field.trailingAnchor],
        previewHeight,
        [send.topAnchor constraintEqualToAnchor:webPreview.bottomAnchor constant:6],
        [send.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-14],
        [send.trailingAnchor constraintEqualToAnchor:field.trailingAnchor],
        [controls.trailingAnchor constraintEqualToAnchor:send.leadingAnchor constant:-12],
        [controls.centerYAnchor constraintEqualToAnchor:send.centerYAnchor],
        [status.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [status.centerYAnchor constraintEqualToAnchor:send.centerYAnchor],
        [spinner.leadingAnchor constraintEqualToAnchor:status.trailingAnchor constant:8],
        [spinner.trailingAnchor constraintLessThanOrEqualToAnchor:controls.leadingAnchor constant:-10],
        [spinner.centerYAnchor constraintEqualToAnchor:status.centerYAnchor]
    ]];
    [window makeFirstResponder:input];
}
- (BOOL)checkChat {
    auto pump=[]{
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.025]];
    };
    double start=now();
    if(!reasoningMenu.hidden) return NO;
    [self prepareDraft:@[@"Anees",@"--think",@"--prefill",@"Unsent draft"]];
    if(running || session || engine || think.state!=NSControlStateValueOn || ![input.string isEqual:@"Unsent draft"] ||
       reasoningMenu.hidden || reasoningMenu.selectedTag!=ReplyBudget::defaultReasoning) return NO;
    [think performClick:nil];
    if(!reasoningMenu.hidden || think.state!=NSControlStateValueOff) return NO;
    input.string=@"What is the capital of France? Reply with just the name.";
    [self submit:nil];
    while(running && now()-start<80) pump();
    if(running || ![transcript.current.body containsString:@"Paris"] || !copy.enabled || !session) {
        NSLog(@"Generation failure %@ / %@",status.stringValue, transcript.current.body);
        return NO;
    }
    NSLog(@"Reply %@ (%@)",transcript.current.body,usage.stringValue);
    if(!engine->parked || engine->active || session->o.limit!=0) return NO;
    const double idle=now();
    while(now()-idle<2.5) pump();
    rusage_info_v4 info{};
    if(proc_pid_rusage(getpid(),RUSAGE_INFO_V4,(rusage_info_t *)&info)==0){
        NSLog(@"Idle footprint %.1f MiB, peak %.1f MiB, model buffer peak %u MiB",
              info.ri_phys_footprint/1048576.,info.ri_lifetime_max_phys_footprint/1048576.,engine->maxBoundMiB);
    }
    // Simulate the OS discarding the cache, then check the transcript is replayed.
    for(id<MTLBuffer> b in engine->gpu.buffers) [b setPurgeableState:MTLPurgeableStateEmpty];
    [self toggleCache:cacheItem];
    input.string=@"What city did you just name? Reply with just the name again.";
    [self submit:nil];
    while(running && now()-start<85) pump();
    if(running || ![transcript.current.body containsString:@"Paris"] || [transcript.current.body containsString:@"<|im_end|>"] || !session || !engine->parked) return NO;
    if(session->o.spare) return NO;
    [self toggleCache:cacheItem];
    NSLog(@"Recovered previous turn %@",transcript.current.body);
    auto before=session->tokens;
    session->cancelled=[]() -> bool {throw ResourcePause("Simulated pressure");};
    try {
        session->turn("This turn must be discarded.");
        return NO;
    } catch(const ResourcePause &) {
        if(session->tokens!=before || session->pos!=0 || engine->allocated || engine->active || !engine->parked) return NO;
        NSLog(@"Chat preserved after simulated pressure");
    }
    auto previous=transcript.current;
    input.string=@"Explain in detail how its public transportation system works.";
    [self submit:nil];
    while(running && (previous==transcript.current || !transcript.current.body.length) && now()-start<90) pump();
    if(!running || previous==transcript.current || !transcript.current.body.length) return NO;
    [self submit:nil];
    while(running && now()-start<95) pump();
    if(running || !session || !session->stats.stopped || engine->active || !engine->parked) return NO;
    [self reset:nil];
    if(engine || session || chat.string.length || welcome.hidden) return NO;
    // Exercise the real special token at the Think / answer boundary.
    Options test; test.thinking=test.greedy=true; test.timings=false;
    engine=std::make_unique<Engine>(test.ctx,true);
    tokenizer=std::make_unique<Tokenizer>(coreInfo.path);
    session=std::make_unique<Session>(*engine,*tokenizer,test);
    [think performClick:nil];
    if(reasoningMenu.hidden || ![reasoningMenu selectItemWithTag:8192]) return NO;
    input.string=@"Reply with just the word Paris in bold Markdown.";
    [self submit:nil];
    while(running && now()-start<140) pump();
    auto t=transcript.current;
    if(running || !session || session->o.limit!=0 || session->o.thinkBudget!=8192 ||
       session->stats.transition!=ReplyBudget::Switch::Natural || reasoningMenu.hidden ||
       !answerNowButton.hidden || think.hidden || !t.thought.length || ![t.body containsString:@"**Paris**"] ||
       [chat.string containsString:@"**Paris**"] || [chat.string containsString:@"</think>"] ||
       ![chat.string containsString:@"Show reasoning"] || ![chat.string containsString:@"Paris"] ||
       ![t.source isEqual:t.body]) return NO;
    NSLog(@"Think reply rendered. Copy source contains only the final answer.");
    // Exercise changing the budget in an existing chat, then the live button.
    [reasoningMenu addItemWithTitle:@"3 tokens (test)"];
    reasoningMenu.lastItem.tag=3;
    for(bool manual : {false,true}){
        if(manual){
            engine=std::make_unique<Engine>(test.ctx,true);
            tokenizer=std::make_unique<Tokenizer>(coreInfo.path);
            session=std::make_unique<Session>(*engine,*tokenizer,test);
        }
        if(![reasoningMenu selectItemWithTag:manual?32768:3]) return NO;
        const auto beforeReply=session->tokens.size();
        input.string=@"Reply with just the word Paris in bold Markdown.";
        [self submit:nil];
        if(answerNowButton.hidden || !answerNowButton.enabled || !think.hidden || !reasoningMenu.hidden) return NO;
        double deadline=now()+40;
        if(manual){
            while(running && !transcript.current.thought.length && now()<deadline) pump();
            if(!running || answerNowButton.hidden || !transcript.current.thought.length ||
               ![status.stringValue containsString:@"Thinking"]) return NO;
            [self requestAnswer:answerNowButton];
            if(answerNowButton.enabled || !answerRequested || stopped) return NO;
        }
        while(running && now()<deadline) pump();
        auto reply=transcript.current;
        if(running || !session || !engine->parked || !answerNowButton.hidden || think.hidden || reasoningMenu.hidden ||
           session->o.thinkBudget!=(manual?32768u:3u) || session->o.limit!=0 ||
           session->stats.transition!=(manual?ReplyBudget::Switch::Requested:ReplyBudget::Switch::Limit) ||
           (!manual && session->stats.reasoningTokens!=3) || session->stats.stopped ||
           std::count_if(session->tokens.begin()+beforeReply,session->tokens.end(),Tokenizer::endsThinking)!=1 ||
           ![reply.body containsString:@"Paris"] || ![reply.source isEqual:reply.body] ||
           [chat.string containsString:@"</think>"] || !copy.enabled){
            NSLog(@"Think transition failed (%d) %@ / %@",manual,status.stringValue,reply.body);
            return NO;
        }
        NSLog(@"%@ produced an answer after %u reasoning tokens.",manual?@"Answer now":@"Automatic cutoff",session->stats.reasoningTokens);
        [self reset:nil];
    }
    return YES;
}
- (void)reset:(id)sender {
    if(running || voiceSession || ![self saveIfNeeded]) return;
    [self displayRecord:nil];
}
- (void)copyReply:(id)sender {
    if(!transcript.current.source.length) return;
    auto rendered=markdown::render(transcript.current.source,false);
    auto rich=[rendered RTFFromRange:{0,rendered.length} documentAttributes:@{}];
    auto pasteboard=NSPasteboard.generalPasteboard;
    [pasteboard clearContents];
    if(rich) [pasteboard setData:rich forType:NSPasteboardTypeRTF];
    [pasteboard setString:markdown::plain(rendered) forType:NSPasteboardTypeString];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if(item.action==@selector(openVoice:)) return !running && !voiceSession && !window.attachedSheet;
    if(voiceSession && item.target==self) return NO;
    if(item.action==@selector(showModelSettings:)) return !running && !window.attachedSheet;
    if(item.action==@selector(toggleCache:)) return modelConfig.qwen() && modelConfig.streamed() && !window.attachedSheet;
    if(item.action==@selector(toggleMemory:)) item.state=[self memoryEnabled]?NSControlStateValueOn:NSControlStateValueOff;
    if(item.action==@selector(toggleMemory:) || item.action==@selector(rememberFact:) ||
       item.action==@selector(forgetCategory:) || item.action==@selector(forgetAllMemories:))
        return !running && historyDirectory && !window.attachedSheet &&
               (item.action!=@selector(rememberFact:) || [self memoryEnabled]);
    if(item.action==@selector(pickFiles:)) return attach.enabled;
    if(item.action==@selector(copyMarkdown:) || item.action==@selector(exportReply:)) return copy.enabled && !running && !window.attachedSheet;
    return YES;
}
- (void)copyMarkdown:(id)sender {
    if(!copy.enabled || !transcript.current.source.length) return;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:transcript.current.source forType:NSPasteboardTypeString];
}
- (BOOL)ensureGeneratedFile:(AneesGeneratedFile *)file {
    if(!file) return NO;
    if(file.path.length && [NSFileManager.defaultManager isReadableFileAtPath:file.path]) return YES;
    return qexport::materialize(file,historyDirectory,!file.fromTag);
}
- (void)saveGeneratedFile:(AneesGeneratedFile *)file {
    if(running || window.attachedSheet) return;
    if(![self ensureGeneratedFile:file]){
        status.stringValue=@"Could not prepare the generated file.";
        NSBeep();
        return;
    }
    NSSavePanel *panel=[NSSavePanel savePanel];
    panel.canCreateDirectories=YES;
    panel.nameFieldStringValue=file.name;
    panel.prompt=@"Save";
    panel.message=[NSString stringWithFormat:@"Save generated %@ file.",file.ext.uppercaseString];
    NSURL *downloads=[NSFileManager.defaultManager URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;
    if(downloads) panel.directoryURL=downloads;
    [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse result){
        if(result!=NSModalResponseOK || !panel.URL) return;
        NSData *bytes=[NSData dataWithContentsOfFile:file.path];
        NSError *err=nil;
        if(bytes.length && [bytes writeToURL:panel.URL options:NSDataWritingAtomic error:&err]){
            self->status.stringValue=[NSString stringWithFormat:@"Saved %@",panel.URL.lastPathComponent];
            self->status.toolTip=panel.URL.path;
        }else{
            self->status.stringValue=@"Could not save file.";
            self->status.toolTip=err.localizedDescription;
            NSBeep();
        }
    }];
}
- (void)openGeneratedFile:(AneesGeneratedFile *)file {
    if(!file || !qexport::canOpenDirectly(file.ext)) return;
    if(![self ensureGeneratedFile:file]){
        status.stringValue=@"Could not open generated file.";
        NSBeep();
        return;
    }
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:file.path]];
}
- (void)revealGeneratedFile:(AneesGeneratedFile *)file {
    if(![self ensureGeneratedFile:file]){
        status.stringValue=@"Could not locate generated file.";
        NSBeep();
        return;
    }
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:file.path]]];
}
- (void)exportFormatChanged:(NSPopUpButton *)sender {
    NSSavePanel *panel=(NSSavePanel *)sender.window;
    if(![panel isKindOfClass:NSSavePanel.class]) return;
    NSString *ext=sender.selectedItem.representedObject;
    if(!ext.length) return;
    NSString *cur=panel.nameFieldStringValue?:@"Anees_Reply";
    NSString *stem=[cur stringByDeletingPathExtension];
    if(!stem.length) stem=@"Anees_Reply";
    panel.nameFieldStringValue=[stem stringByAppendingPathExtension:ext];
}
- (void)exportReply:(id)sender {
    if(running || window.attachedSheet || !transcript.current.source.length) return;
    NSString *source=[transcript.current.source copy];
    NSString *prompt=[transcript.current.prompt copy];
    NSArray<NSArray<NSString *> *> *formats=@[
        @[@"PDF Document (.pdf)",@"pdf"],
        @[@"Word Document (.docx)",@"docx"],
        @[@"Word 97-2004 (.doc)",@"doc"],
        @[@"Excel Workbook (.xlsx)",@"xlsx"],
        @[@"Excel 97-2003 (.xls)",@"xls"],
        @[@"PowerPoint Presentation (.pptx)",@"pptx"],
        @[@"Markdown (.md)",@"md"],
        @[@"HTML Document (.html)",@"html"],
        @[@"Rich Text (.rtf)",@"rtf"],
        @[@"CSV Spreadsheet (.csv)",@"csv"],
        @[@"Plain Text (.txt)",@"txt"]
    ];
    NSSavePanel *panel=[NSSavePanel savePanel];
    panel.canCreateDirectories=YES;
    panel.prompt=@"Export";
    panel.message=@"Export the latest Anees reply to a local file.";
    panel.nameFieldStringValue=qexport::deriveFilename(source,prompt,@"pdf");
    NSURL *downloads=[NSFileManager.defaultManager URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;
    if(downloads) panel.directoryURL=downloads;
    NSView *acc=[[NSView alloc] initWithFrame:NSMakeRect(0,0,340,38)];
    NSTextField *lbl=label(@"Format:",13,NSFontWeightRegular,NSColor.labelColor);
    NSPopUpButton *pop=[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    for(NSArray<NSString *> *row in formats){
        [pop addItemWithTitle:row[0]];
        pop.lastItem.representedObject=row[1];
    }
    pop.target=self;
    pop.action=@selector(exportFormatChanged:);
    lbl.translatesAutoresizingMaskIntoConstraints=NO;
    pop.translatesAutoresizingMaskIntoConstraints=NO;
    [acc addSubview:lbl]; [acc addSubview:pop];
    [NSLayoutConstraint activateConstraints:@[
        [lbl.leadingAnchor constraintEqualToAnchor:acc.leadingAnchor constant:16],
        [lbl.centerYAnchor constraintEqualToAnchor:acc.centerYAnchor],
        [pop.leadingAnchor constraintEqualToAnchor:lbl.trailingAnchor constant:8],
        [pop.trailingAnchor constraintEqualToAnchor:acc.trailingAnchor constant:-16],
        [pop.centerYAnchor constraintEqualToAnchor:acc.centerYAnchor]
    ]];
    panel.accessoryView=acc;
    [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse result){
        if(result!=NSModalResponseOK || !panel.URL) return;
        NSString *chosenExt=pop.selectedItem.representedObject?:@"pdf";
        NSString *targetName=panel.URL.lastPathComponent;
        if(!targetName.pathExtension.length) targetName=[targetName stringByAppendingPathExtension:chosenExt];
        try {
            NSData *data=qexport::generateBytes(source,targetName,true);
            NSError *err=nil;
            if(data.length && [data writeToURL:panel.URL options:NSDataWritingAtomic error:&err]){
                self->status.stringValue=[NSString stringWithFormat:@"Exported %@",panel.URL.lastPathComponent];
                self->status.toolTip=panel.URL.path;
            }else{
                self->status.stringValue=@"Could not export reply.";
                self->status.toolTip=err.localizedDescription;
                NSBeep();
            }
        }catch(const std::exception &e){
            self->status.stringValue=@"Could not export reply.";
            self->status.toolTip=[NSString stringWithUTF8String:e.what()];
            NSBeep();
        }
    }];
}
- (void)toggleCache:(NSMenuItem *)item {
    if(!modelConfig.qwen() || !modelConfig.streamed()) return;
    item.state=item.state==NSControlStateValueOn?NSControlStateValueOff:NSControlStateValueOn;
}
- (void)requestAnswer:(id)sender {
    if(!running || answerNowButton.hidden || !answerNowButton.enabled) return;
    answerRequested=true;
    answerNowButton.enabled=NO;
    status.stringValue=@"Switching to answer…";
}
- (void)submit:(id)sender {
    if(voiceSession) return;
    if(running){
        stopped=true;
        send.enabled=answerNowButton.enabled=NO;
        status.stringValue=@"Stopping…";
        return;
    }
    if(window.attachedSheet) return;
    NSString *text=[input.string copy];
    NSString *fact=q4::memoryRequest(text);
    if(fact){
        [self submitMemory:fact prompt:text];
        return;
    }
    NSArray<QwenAttachment *> *files=[pendingFiles copy];
    if(![self checkFileTypes:files]) return;
    if(!files.count && ![text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) return;
    BOOL wiki=[self useWiki:text];
    NSArray *wikiContext=wiki?(transcript.current.wiki?:@[]):nil;
    const auto exportReq=wiki?qexport::Request{}:qexport::detectRequest(text);
    auto mode=(files.count || wiki)?qweb::Mode::Offline:[self webMode];
    const auto plan=qweb::plan(text,mode);
    if(!plan.error.empty()){
        [self previewWeb];
        status.stringValue=@"Web request blocked. Edit the query or select Offline.";
        status.toolTip=qweb::reader::fromBytes(plan.error);
        NSBeep();
        return;
    }
    BOOL thinking=think.state==NSControlStateValueOn;
    const unsigned requested=unsigned(reasoningMenu.selectedTag);
    BOOL spare=modelConfig.qwen() && modelConfig.streamed() && cacheItem.state==NSControlStateValueOn;
    stopped=false; answerRequested=false;
    running=YES; voiceButton.enabled=NO; modelButton.enabled=clear.enabled=think.enabled=copy.enabled=exportButton.enabled=historyButton.enabled=memoryButton.enabled=webMenu.enabled=NO;
    [self refreshFiles];
    [historyPopover close];
    [drafts removeObjectForKey:chatID?:@""];
    [fileDrafts removeObjectForKey:chatID?:@""];
    [self updateThinkControls:nil];
    think.hidden=thinking;
    answerNowButton.hidden=!thinking; answerNowButton.enabled=thinking;
    status.toolTip=nil;
    send.title=@"Stop"; [spinner startAnimation:nil];
    [input.undoManager removeAllActions]; input.string=@""; input.needsDisplay=YES;
    status.stringValue=session?@"Reading message…":(committedTokens.length?@"Restoring context…":@"Checking model…");
    if(!plan.query.empty() || !plan.urls.empty()) status.stringValue=@"Preparing web lookup…";
    NSData *prior=committedTokens;
    NSURL *memoryDirectory=[self memoryEnabled]?historyDirectory:nil;
    NSArray *priorVisuals=committedVisuals;
    if(files.count) status.stringValue=@"Reading attachments…";
    dispatch_async(queue, ^{
        @autoreleasepool {
            [self generate:text thinking:thinking budget:requested spare:spare prior:prior web:plan mode:mode
                     files:files visuals:priorVisuals memory:memoryDirectory wiki:wikiContext exportRequest:exportReq];
        }
    });
}
- (void)generate:(NSString *)text thinking:(BOOL)thinking budget:(unsigned)requested spare:(BOOL)spare prior:(NSData *)prior
             web:(const qweb::Plan &)plan mode:(qweb::Mode)mode files:(NSArray<QwenAttachment *> *)files
         visuals:(NSArray *)priorVisuals memory:(NSURL *)memoryDirectory wiki:(NSArray *)wikiContext
   exportRequest:(qexport::Request)exportReq {
    NSString *error=nil;
    NSString *memoryNote=nil;
    BOOL cancelled=NO,started=NO,readingFiles=NO;
    unsigned prefill=0,capacity=0,allowance=0;
    Session::Stats stats;
    NSData *completed=nil;
    NSArray *completedVisuals=nil;
    string bytes;
    try {
        if(!session || !session->loaded()){
            modelConfig.verifyFiles();
            Engine::checkPreload(modelConfig,true);
        }
        if(!tokenizer){
            auto identity=qwiki::identity(modelConfig);
            if(modelConfig.gemma()) tokenizer=std::make_unique<GemmaTokenizer>(gemmaModel.path,identity);
            else if(modelConfig.muse()) tokenizer=std::make_unique<MuseTokenizer>(modelConfig.museFile().file.path,identity);
            else tokenizer=std::make_unique<Tokenizer>(tokenizerFile(modelConfig.quant).path,identity);
        }
        auto cancel=[self]{return bool(self->stopped);};
        auto progress=[self](NSString *message){
            dispatch_async(dispatch_get_main_queue(),^{
                if(!self->stopped) self->status.stringValue=message;
            });
        };
        qfiles::Prepared content;
        qweb::Research result;
        qwiki::Context docs;
        if(files.count){
            readingFiles=YES;
            size_t past=0;
            for(NSDictionary *v in priorVisuals) past+=[v[@"data"] length]/(2048*sizeof(float));
            content=qfiles::prepare(files,text,*tokenizer,prior.length/sizeof(int),past,thinking,cancel,progress);
            readingFiles=NO;
        }else if(wikiContext){
            docs=qwiki::lookup(text,wikiContext,*tokenizer,prior.length/sizeof(int),thinking,modelConfig);
            result.prompt=text.UTF8String;
            memoryNote=@"Used Anees Wiki";
        }else result=qweb::research(plan,mode,text,*tokenizer,prior.length/sizeof(int),thinking,cancel,progress);
        NSString *display=content.display?:text;
        NSString *spoken=content.spoken;
        if(stopped) throw Cancelled();
        auto sources=result.sources;
        auto webInfo=result.summary;
        if(!session || (session->tokens.empty() && session->o.thinking!=bool(thinking))){
            Options o; o.thinking=thinking; o.timings=false; o.greedy=greedyForChecks;
            o.seed=std::random_device{}();
            if(!modelConfig.qwen() && priorVisuals.count) throw runtime_error("Select Qwen4 to restore visual context.");
            if(modelConfig.gemma())
                session=std::make_unique<GemmaSession>(modelConfig,dynamic_cast<GemmaTokenizer &>(*tokenizer),o);
            else if(modelConfig.muse()){
                session=std::make_unique<MuseSession>(modelConfig,dynamic_cast<MuseTokenizer &>(*tokenizer),o);
            }else{
                if(!engine) engine=std::make_unique<Engine>(o.ctx,true,modelConfig);
                session=std::make_unique<Session>(*engine,*tokenizer,o);
                qfiles::restoreVisuals(*engine,priorVisuals);
            }
            if(prior.length){
                // A new session starts at position zero. The next prefill
                // rebuilds its state from exactly the accepted token IDs.
                session->tokens.resize(prior.length/sizeof(int));
                [prior getBytes:session->tokens.data() length:prior.length];
            }
        }
        session->o.spare=spare;
        session->o.thinkBudget=requested;
        session->onBegin=[self,display,spoken,thinking,sources,webInfo,topics=docs.topics,&started,&prefill,&capacity,&allowance](unsigned used,unsigned room,unsigned n){
            started=YES;
            prefill=used; capacity=room; allowance=n;
            dispatch_async(dispatch_get_main_queue(),^{
                [self updateUsage:used];
                if(!self->stopped && !self->answerRequested)
                    self->status.stringValue=[NSString stringWithFormat:@"Reading message…   ·   %@ tokens available",numberOfTokens(room)];
                self->welcome.hidden=YES;
                [self->transcript begin:display thinking:thinking];
                self->transcript.current.sources=sources;
                self->transcript.current.webInfo=webInfo;
                self->transcript.current.wiki=topics;
                if(spoken.length){
                    self->transcript.current.spoken=spoken;
                    [self->transcript flush];
                }
                [self checkpoint:YES];
            });
        };
        session->cancelled=[self]{return bool(self->stopped);};
        session->onLoad=[progress,last=-1](size_t done,size_t total) mutable {
            int percent=int(done*100/total);
            if(percent!=last){
                last=percent;
                progress([NSString stringWithFormat:@"Loading weights into RAM…   %d%%",percent]);
            }
        };
        session->onPrefill=[self,&prefill,previous=prior.length/sizeof(int)](unsigned done,unsigned total){
            BOOL restoring=total==prefill && done<previous;
            dispatch_async(dispatch_get_main_queue(),^{
                if(!self->stopped && !self->answerRequested)
                    self->status.stringValue=[NSString stringWithFormat:@"%@   ·   %@ / %@ tokens",
                        restoring?@"Restoring context…":@"Reading message…",
                        numberOfTokens(done),numberOfTokens(total)];
            });
        };
        session->answerNow=[self]{return bool(self->answerRequested);};
        // Only a model-specific control token can end the reasoning phase.
        session->emit=[self,&bytes,&prefill,&capacity,&allowance,inThought=bool(thinking),count=0u,answerStart=0u](int token,const string &piece) mutable {
            ++count;
            BOOL boundary=inThought && self->session->endsReasoning(token);
            if(!boundary) bytes+=piece;
            NSString *s=[[NSString alloc] initWithBytes:bytes.data() length:bytes.size() encoding:NSUTF8StringEncoding];
            if(!s && !boundary && bytes.size()<8) return;
            if(!s) s=@"�";
            bytes.clear();
            if(boundary){inThought=false; answerStart=count;}
            const bool reasoning=inThought;
            const unsigned progress=count-answerStart,limit=reasoning?allowance:capacity-answerStart;
            const unsigned used=prefill+count;
            dispatch_async(dispatch_get_main_queue(),^{
                [self updateUsage:used];
                if(boundary){
                    self->answerNowButton.hidden=YES;
                    self->think.hidden=NO;
                }
                if(!self->stopped && (!reasoning || !self->answerRequested))
                    self->status.stringValue=[NSString stringWithFormat:@"%@   ·   %@ / %@ tokens",
                        reasoning?@"Thinking…":@"Writing answer…",numberOfTokens(progress),numberOfTokens(limit)];
                [self->transcript push:s endsThinking:boundary];
                [self checkpoint:NO];
            });
        };
        auto addExportGuidance=[&](std::vector<int> &targetPrefix,const std::string &promptText){
            if(!exportReq.active() || wikiContext) return;
            auto guide=tokenizer->encode(qexport::promptInstruction(exportReq));
            const size_t projected=session->tokens.size()+targetPrefix.size()+guide.size()+
                tokenizer->turn(promptText,session->tokens.empty(),thinking).size();
            if(projected+256<q4::Options{}.ctx)
                targetPrefix.insert(targetPrefix.end(),guide.begin(),guide.end());
        };
        if(files.count){
            addExportGuidance(content.prefix,content.question);
            session->turn(content.question,content.prefix,content.visuals);
        }else {
            std::vector<int> prefix=std::move(docs.prefix);
            if(!wikiContext && memoryDirectory && plan.query.empty() && plan.urls.empty()){
                try {
                    prefix=memoryPrefix(memoryDirectory,text,*tokenizer,session->tokens.size(),thinking);
                    if(!prefix.empty()) memoryNote=@"Used saved memories";
                }catch(const std::exception &e){
                    memoryNote=[NSString stringWithFormat:@"Saved memories unavailable — %s",e.what()];
                }
            }
            addExportGuidance(prefix,result.prompt);
            if(stopped) throw Cancelled();
            session->turn(result.prompt,prefix);
        }
        stats=session->stats;
        completed=[NSData dataWithBytes:session->tokens.data() length:session->tokens.size()*sizeof(int)];
        if(engine) completedVisuals=qfiles::saveVisuals(engine->visuals);
    }catch(const Cancelled &){
        cancelled=YES;
    }catch(const qweb::WebError &e){
        if(stopped) cancelled=YES;
        else error=[NSString stringWithUTF8String:e.what()];
    }catch(const ResourcePause &e){
        error=[NSString stringWithUTF8String:e.what()];
        if(session) error=[error stringByAppendingString:@" Earlier messages are preserved."];
    }catch(const std::length_error &e){
        error=[NSString stringWithUTF8String:e.what()];
    }catch(const std::exception &e){
        if(stopped) cancelled=YES;
        else error=[NSString stringWithUTF8String:e.what()];
        // A failed or cancelled attachment read precedes any session mutation.
        if(!readingFiles){session.reset(); tokenizer.reset(); engine.reset();}
    }
    if(session){
        session->emit={}; session->onBegin={}; session->onPrefill={}; session->onLoad={};
        session->cancelled=[] {return false;}; session->answerNow=[] {return false;};
    }
    BOOL incompleteByte=!bytes.empty();
    dispatch_async(dispatch_get_main_queue(),^{
        self->running=NO; self->voiceButton.enabled=YES;
        // A warning or cancellation may have arrived during attachment or
        // web preparation, before the inference loop took ownership.
        if((self->releaseAfterReply || cancelled || error) && self->session && self->session->loaded())
            self->session->releaseWeights();
        self->releaseAfterReply=NO;
        self->modelButton.enabled=self->webMenu.enabled=self->memoryButton.enabled=YES;
        self->answerNowButton.hidden=YES; self->think.hidden=NO;
        [self updateThinkControls:nil];
        self->send.title=@"Send  ⌘↩"; self->send.enabled=self->clear.enabled=self->historyButton.enabled=YES;
        if(completed){
            self->committedTokens=completed;
            self->committedVisuals=completedVisuals;
            self->pendingFiles=nil;
        }
        self->think.enabled=!self->committedTokens.length;
        BOOL full=self->committedTokens.length/sizeof(int)>=32768;
        [self updateUsage:self->committedTokens.length/sizeof(int)];
        auto reply=self->transcript.current;
        if(started){
            if(incompleteByte) [self->transcript push:@"�" endsThinking:NO];
            NSString *notice=cancelled?@"Stopped before answering.":error;
            if(error || cancelled)
                notice=[notice stringByAppendingString:@" This turn is excluded from the model’s context."];
            if(!notice && ![reply.body stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length){
                if(stats.stopped) notice=@"Stopped before answering.";
                else if(stats.truncated) notice=@"No answer fit in the remaining tokens. Try a shorter prompt or start a new chat.";
            }else if(!notice && stats.truncated && !stats.stopped){
                notice=full?@"Conversation full. Start a new chat to continue.":@"Reply limit reached. Ask Anees to continue.";
            }else if(!notice && stats.stopped){
                notice=@"Stopped.";
            }
            if(!error && !cancelled && reply.body.length){
                auto generated=qexport::finalizeReply(reply.body,text,stats.stopped?qexport::Request{}:exportReq,self->historyDirectory);
                if(generated.count) reply.generatedFiles=generated;
            }
            [self->transcript finish:notice];
        }
        self->copy.title=reply.onlyReasoning?@"Copy reasoning":@"Copy reply";
        self->copy.enabled=reply.source.length>0;
        self->exportButton.enabled=self->copy.enabled;
        [self->spinner stopAnimation:nil];
        if(error || cancelled){
            if(!self->input.string.length){self->input.string=text; self->input.needsDisplay=YES;}
            self->status.stringValue=cancelled?@"Stopped":error;
            self->status.toolTip=error;
        }else{
            self->status.toolTip=nil;
            if(thinking){
                NSString *phase=stats.transition==ReplyBudget::Switch::Limit?@"Reasoning budget used":
                    (stats.transition==ReplyBudget::Switch::Requested?@"Answer now selected":@"Reasoning");
                self->status.toolTip=[NSString stringWithFormat:@"%@  ·  %u tokens",phase,stats.reasoningTokens];
            }
            if(self->modelConfig.qwen() && self->modelConfig.streamed() && self->modelConfig.quant==Quant::Q4){
                NSString *memory=[NSString stringWithFormat:@"Peak model buffer budget %.2f GB\n%zu expert reads served by the adaptive cache. Active weights released.",
                                  stats.peakBudgetBytes/1e9,stats.spareHits];
                self->status.toolTip=self->status.toolTip.length ?
                    [NSString stringWithFormat:@"%@\n%@",self->status.toolTip,memory] : memory;
            }
            NSString *weights=self->session->loaded()?@"Weights loaded":@"Weights released";
            self->status.stringValue=[NSString stringWithFormat:@"%@%zu tokens   ·   %.1f tokens/s   ·   %@",
                stats.stopped?@"Stopped   ·   ":(full?@"Context full   ·   ":(stats.truncated?@"Limit reached   ·   ":@"")),stats.count,stats.rate,weights];
            if(memoryNote){
                self->status.stringValue=[memoryNote stringByAppendingFormat:@"   ·   %@",self->status.stringValue];
                self->status.toolTip=self->status.toolTip.length?
                    [memoryNote stringByAppendingFormat:@"\n%@",self->status.toolTip]:memoryNote;
            }
            if(reply.generatedFiles.count){
                NSString *note=reply.generatedFiles.count==1?
                    [NSString stringWithFormat:@"Generated %@",reply.generatedFiles.firstObject.name]:
                    [NSString stringWithFormat:@"Generated %lu files",(unsigned long)reply.generatedFiles.count];
                self->status.stringValue=[note stringByAppendingFormat:@"   ·   %@",self->status.stringValue];
            }
        }
        if(started && self->historyDirectory){
            self->historyDirty=YES;
            [self saveIfNeeded];
        }
        [self refreshFiles];
        if(error && files.count && !self->historyDirty) [self fileError:error];
        [self->window makeFirstResponder:self->input];
        if(self->quitAfterReply){
            self->quitAfterReply=NO;
            [NSApp replyToApplicationShouldTerminate:[self readyToQuit]];
        }
    });
}
@end

#include "voice/mac-voice.h"
#include "test-markdown.h"
#include "test-chat-history.h"
#include "test-models.h"
#include "test-web.h"
#include "test-attachments.h"
#include "test-wiki.h"
#include "test-export.h"

int main(int argc,char **argv){
    @autoreleasepool {
        NSURL *root=NSBundle.mainBundle.bundleURL.URLByDeletingLastPathComponent;
        if(chdir(root.fileSystemRepresentation)) return 1;
        if(argc==2 && string(argv[1])=="--voice-relay") return runVoiceRelay();
        NSApplication *app=NSApplication.sharedApplication;
        __attribute__((objc_precise_lifetime)) LocalChat *delegate=[LocalChat new];
        app.delegate=delegate;
        if(argc>=2 && string(argv[1])=="--check-voice-vision"){
            [delegate setup];
            return [delegate checkVoiceVision:argc==3?@(argv[2]):nil]?0:19;
        }
        if(argc==2 && string(argv[1])=="--check-voice"){
            [delegate setup];
            return [delegate checkVoice]?0:17;
        }
        if(argc>=2 && string(argv[1])=="--check-voice-live"){
            [delegate setup];
            return [delegate checkVoiceLive:argc==3?@(argv[2]):nil]?0:18;
        }
        if(argc==2 && string(argv[1])=="--check-models"){
            [delegate setup];
            try {return [delegate checkModels]?0:15;}
            catch(const std::exception &e){std::cerr<<e.what()<<"\n";return 15;}
        }
        if(argc>=2 && string(argv[1])=="--check-muse"){
            [delegate setup];
            string key=argc>2?argv[2]:"iq2",mode=argc>3?argv[3]:"hybrid";
            if(argc>4 || (key!="iq2" && key!="iq3" && key!="q4") ||
               (mode!="hybrid" && mode!="core" && mode!="full")){
                std::cerr<<"--check-muse [iq2|iq3|q4] [hybrid|core|full]\n"; return 16;
            }
            ModelConfig choice{key=="iq2"?Quant::IQ2:key=="iq3"?Quant::IQ3:Quant::Q4,
                mode=="hybrid"?LoadMode::Hybrid:mode=="core"?LoadMode::Core:LoadMode::Full,ModelFamily::Muse};
            try {return [delegate checkMuse:choice]?0:16;}
            catch(const std::exception &e){std::cerr<<e.what()<<"\n";return 16;}
        }
        if(argc>=2 && string(argv[1])=="--check-gemma"){
            [delegate setup];
            string mode=argc>2?argv[2]:"core";
            if(argc>3 || (mode!="hybrid" && mode!="core" && mode!="full")){
                std::cerr<<"--check-gemma [hybrid|core|full]\n"; return 21;
            }
            ModelConfig choice{Quant::Q4,mode=="hybrid"?LoadMode::Hybrid:mode=="core"?LoadMode::Core:LoadMode::Full,ModelFamily::Gemma};
            try {return [delegate checkGemma:choice]?0:21;}
            catch(const std::exception &e){std::cerr<<e.what()<<"\n";return 21;}
        }
        if(argc==2 && (string(argv[1])=="--check-wiki" || string(argv[1])=="--check-wiki-live")){
            [delegate setup];
            try {return [delegate checkWiki:string(argv[1])=="--check-wiki-live"]?0:14;}
            catch(const std::exception &e){std::cerr<<e.what()<<"\n";return 14;}
        }
        if(argc==2 && (string(argv[1])=="--check-export" || string(argv[1])=="--check-export-live")){
            [delegate setup];
            try {return [delegate checkExport:string(argv[1])=="--check-export-live"]?0:20;}
            catch(const std::exception &e){std::cerr<<e.what()<<"\n";return 20;}
        }
        if(argc==2 && (string(argv[1])=="--check-web" || string(argv[1])=="--check-web-live")){
            [delegate setup];
            try {return [delegate checkWeb:string(argv[1])=="--check-web-live"]?0:11;}
            catch(const std::exception &e){std::cerr<<e.what()<<"\n";return 11;}
        }
        if(argc==2 && (string(argv[1])=="--check-files" || string(argv[1])=="--check-speech")){
            [delegate setup];
            try {return (string(argv[1])=="--check-files"?[delegate checkFiles]:[delegate checkSpeech])?0:12;}
            catch(const std::exception &e){std::cerr<<e.what()<<"\n";return 12;}
        }
        if(argc==2 && string(argv[1])=="--check-memory"){
            [delegate setup];
            try {return [delegate checkMemory]?0:13;}
            catch(const std::exception &e){std::cerr<<e.what()<<"\n";return 13;}
        }
        if(argc==2 && string(argv[1])=="--check-history"){
            [delegate setup];
            return [delegate checkHistory]?0:9;
        }
        if(argc==3 && string(argv[1])=="--write-history-test"){
            [delegate setup];
            return [delegate writeHistoryTest:@(argv[2])]?0:10;
        }
        if(argc>=2 && string(argv[1])=="--check-markdown"){
            [delegate setup];
            NSString *sample=argc==3?[NSString stringWithContentsOfFile:@(argv[2]) encoding:NSUTF8StringEncoding error:nil]:nil;
            if(argc==3 && !sample) return 6;
            try {return [delegate checkMarkdown:sample]?0:7;}
            catch(const std::exception &e){std::cerr<<e.what()<<"\n"; return 8;}
        }
        if(argc==2 && string(argv[1])=="--check-chat") {
            [delegate setup];
            return [delegate checkChat]?0:5;
        }
        if(argc>=2 && string(argv[1])=="--check-ui") {
            [delegate setup];
            [delegate prepareDraft:NSProcessInfo.processInfo.arguments];
            auto view=[delegate chatContent];
            if(!view) return 2;
            view.layer.backgroundColor=NSColor.windowBackgroundColor.CGColor;
            [view layoutSubtreeIfNeeded];
            [view displayIfNeeded];
            for(NSView *v in view.subviews) {
                if(v.hasAmbiguousLayout) {NSLog(@"Ambiguous layout %@",v);return 4;}
            }
            auto rep=[view bitmapImageRepForCachingDisplayInRect:view.bounds];
            [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
            auto data=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
            return [data writeToFile:@"build-native/window.png" atomically:YES]?0:3;
        }
        [app run];
        (void)delegate;
    }
}
