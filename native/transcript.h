#pragma once
#include "markdown.h"
#include "web-citations.h"

// Each answer owns just its range in the transcript. Earlier replies stay
// selectable while a new one streams or a disclosure changes height.
@interface QwenReply : NSObject
@property(nonatomic,strong) NSMutableString *body,*thought;
@property(nonatomic,copy) NSString *prompt,*notice,*spoken;
@property(nonatomic,copy) NSString *webInfo;
@property(nonatomic,copy) NSArray<NSDictionary *> *sources;
@property(nonatomic,copy) NSArray<NSString *> *wiki;
@property(nonatomic) NSRange range;
@property(nonatomic) BOOL thinking,expanded,showSpeech;
@property(nonatomic,readonly) BOOL onlyReasoning;
@property(nonatomic,readonly) NSString *source;
- (NSAttributedString *)display;
@end
@implementation QwenReply
- (instancetype)init {
    if((self=[super init])){
        _body=[NSMutableString new];
        _thought=[NSMutableString new];
    }
    return self;
}
- (BOOL)onlyReasoning {
    return _thought.length && ![_body stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length;
}
- (NSString *)source {
    if(self.onlyReasoning || !_sources.count || !_body.length) return self.onlyReasoning?_thought:_body;
    NSMutableString *result=[_body mutableCopy];
    [result appendFormat:@"\n\n### Sources  ·  %@\n\n",_webInfo];
    NSUInteger n=0;
    for(NSDictionary *row in _sources)
        [result appendFormat:@"%lu. <%@>%@\n",++n,row[@"url"],
            [row[@"kind"] isEqual:@"Snippet"]?@" (search snippet)":@""];
    return result;
}
- (NSAttributedString *)display {
    using namespace markdown;
    auto out=[Rich new];
    if(_spoken.length){
        NSString *title=_showSpeech?@"▾  Hide transcript":@"▸  Show transcript";
        NSString *copy=@"Copy transcript";
        Rich *header=[markdown::label([title stringByAppendingFormat:@"      %@",copy],NSColor.secondaryLabelColor) mutableCopy];
        [header addAttribute:NSLinkAttributeName value:@"qwen:speech" range:{0,title.length}];
        [header addAttributes:@{NSLinkAttributeName:@"qwen:copy",codeSource:_spoken} range:[header.string rangeOfString:copy]];
        [out appendAttributedString:header];
        // Treat recognized words and file names as literal text, never as links.
        if(_showSpeech){
            [out appendAttributedString:text([_spoken stringByAppendingString:@"\n"],[NSFont systemFontOfSize:14],
                                              NSColor.labelColor,paragraph(2,8))];
            if(_body.length || _thinking) [out appendAttributedString:markdown::label(@"Anees",NSColor.systemBlueColor,6)];
        }
    }
    if(_thinking || _thought.length){
        NSString *action=_thinking?@"Thinking…":(_expanded?@"Hide reasoning":@"Show reasoning");
        auto title=[NSString stringWithFormat:@"%@  %@",_expanded?@"▾":@"▸",action];
        Rich *toggle=[markdown::label(title,NSColor.secondaryLabelColor) mutableCopy];
        [toggle addAttribute:NSLinkAttributeName value:@"qwen:thought" range:{0,title.length}];
        [out appendAttributedString:toggle];
        if(_expanded && _thought.length){
            [out appendAttributedString:citations::answer(_thought,_sources)];
            if(_body.length) [out appendAttributedString:markdown::label(@"Answer",NSColor.systemBlueColor,9)];
        }
    }
    if(_body.length) [out appendAttributedString:citations::answer(_body,_sources)];
    if(_sources.count && !_thinking) [out appendAttributedString:citations::list(_webInfo,_sources)];
    if(_wiki.count && _body.length && !_thinking){
        [out appendAttributedString:markdown::label(@"Anees Wiki",NSColor.secondaryLabelColor,8)];
        for(NSString *title in _wiki){
            Rich *link=[markdown::label(title,NSColor.linkColor) mutableCopy];
            [link addAttributes:@{NSLinkAttributeName:@"anees:wiki",@"AneesTopic":title}
                          range:NSMakeRange(0,title.length)];
            [out appendAttributedString:link];
        }
    }
    if(_notice.length) [out appendAttributedString:text([_notice stringByAppendingString:@"\n"],
        [NSFont systemFontOfSize:14 weight:NSFontWeightMedium],NSColor.secondaryLabelColor,paragraph(4,8))];
    return out;
}
@end

@interface Transcript : NSObject<NSTextViewDelegate> {
    NSTextView *view;
    NSMutableArray<QwenReply *> *turns;
    BOOL scheduled;
}
@property(nonatomic,readonly) QwenReply *current;
@property(nonatomic,copy) void (^openTopic)(NSString *);
- (instancetype)initWithView:(NSTextView *)target;
- (void)begin:(NSString *)prompt thinking:(BOOL)thinking;
- (void)push:(NSString *)piece endsThinking:(BOOL)boundary;
- (void)finish:(NSString *)notice;
- (void)flush;
- (void)reset;
- (NSArray<NSDictionary *> *)snapshotWithPendingNotice:(NSString *)pending;
- (void)restore:(NSArray<NSDictionary *> *)saved;
@end
@implementation Transcript
- (instancetype)initWithView:(NSTextView *)target {
    if((self=[super init])){
        turns=[NSMutableArray new];
        view=target;
        // Native text tables use TextKit 1 on macOS.
        (void)view.layoutManager;
        view.delegate=self;
        view.selectable=YES;
        view.textContainerInset=NSMakeSize(19,16);
        view.linkTextAttributes=@{NSForegroundColorAttributeName:NSColor.linkColor,
                                  NSCursorAttributeName:NSCursor.pointingHandCursor};
    }
    return self;
}
- (QwenReply *)current { return turns.lastObject; }
- (void)reset {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(flush) object:nil];
    scheduled=NO;
    [turns removeAllObjects];
    view.string=@"";
}
- (QwenReply *)appendPrompt:(NSString *)prompt {
    auto t=[QwenReply new];
    t.prompt=prompt;
    auto storage=view.textStorage;
    [storage appendAttributedString:markdown::label(@"You",NSColor.secondaryLabelColor,turns.count?18:0)];
    [storage appendAttributedString:markdown::prompt(prompt)];
    [storage appendAttributedString:markdown::label(@"Anees",NSColor.systemBlueColor,8)];
    t.range=NSMakeRange(storage.length,0);
    [turns addObject:t];
    return t;
}
- (void)begin:(NSString *)prompt thinking:(BOOL)thinking {
    auto storage=view.textStorage;
    [storage beginEditing];
    [self appendPrompt:prompt].thinking=thinking;
    [storage endEditing];
    [view scrollRangeToVisible:{storage.length,0}];
}
// Save original Markdown, never the attributed display or its action labels.
- (NSArray<NSDictionary *> *)snapshotWithPendingNotice:(NSString *)pending {
    NSMutableArray *records=[NSMutableArray arrayWithCapacity:turns.count];
    for(QwenReply *t in turns){
        NSString *notice=(pending && t==turns.lastObject)?pending:t.notice;
        NSMutableDictionary *row=[@{@"prompt":t.prompt,@"body":[t.body copy],
                    @"thought":[t.thought copy],@"notice":notice?:@""} mutableCopy];
        if(t.spoken.length) row[@"spoken"]=t.spoken;
        if(t.wiki.count) row[@"wiki"]=t.wiki;
        if(t.sources.count){row[@"sources"]=t.sources;row[@"webInfo"]=t.webInfo;}
        [records addObject:[row copy]];
    }
    return records;
}
- (void)restore:(NSArray<NSDictionary *> *)saved {
    [self reset];
    auto storage=view.textStorage;
    [storage beginEditing];
    for(NSDictionary *record in saved) @autoreleasepool {
        QwenReply *t=[self appendPrompt:record[@"prompt"]];
        [t.body appendString:record[@"body"]];
        [t.thought appendString:record[@"thought"]];
        t.notice=record[@"notice"];
        t.spoken=record[@"spoken"];
        t.wiki=record[@"wiki"];
        t.sources=record[@"sources"];
        t.webInfo=record[@"webInfo"];
        NSAttributedString *rendered=[t display];
        t.range=NSMakeRange(storage.length,rendered.length);
        [storage appendAttributedString:rendered];
    }
    [storage endEditing];
    [view scrollRangeToVisible:{storage.length,0}];
}
- (void)refresh:(QwenReply *)t follow:(BOOL)canFollow {
    NSRect visible=view.visibleRect;
    BOOL follow=canFollow && NSMaxY(visible)>=NSHeight(view.bounds)-32;
    NSRange old=t.range,selection=view.selectedRange;
    NSAttributedString *replacement=[t display];
    auto storage=view.textStorage;
    [storage replaceCharactersInRange:old withAttributedString:replacement];
    t.range=NSMakeRange(old.location,replacement.length);
    NSInteger delta=NSInteger(replacement.length)-NSInteger(old.length);
    if(delta && t!=turns.lastObject){
        for(QwenReply *next in turns) if(next.range.location>old.location)
            next.range=NSMakeRange(next.range.location+delta,next.range.length);
    }
    if(selection.length && selection.location!=NSNotFound){
        if(selection.location>=NSMaxRange(old)) selection.location+=delta;
        if(NSMaxRange(selection)<=storage.length) [view setSelectedRange:selection];
    }
    if(follow) [view scrollRangeToVisible:{storage.length,0}];
    else [view scrollPoint:visible.origin];
}
- (void)flush {
    scheduled=NO;
    if(self.current) [self refresh:self.current follow:YES];
}
- (void)push:(NSString *)piece endsThinking:(BOOL)boundary {
    auto t=self.current;
    BOOL hidden=t.thinking && !t.expanded && t.thought.length && !boundary;
    [(t.thinking?t.thought:t.body) appendString:piece];
    if(boundary) t.thinking=NO;
    if(hidden || scheduled) return;
    // A full Markdown pass gets more expensive as a reply grows. Coalesce
    // more tokens on long replies and always flush immediately at completion.
    NSUInteger visibleLength=t.body.length+(t.expanded?t.thought.length:0);
    NSTimeInterval delay=visibleLength>=32768?.50:(visibleLength>=8192?.22:.075);
    scheduled=YES;
    [self performSelector:@selector(flush) withObject:nil afterDelay:delay];
}
- (void)finish:(NSString *)notice {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(flush) object:nil];
    auto t=self.current;
    if(t.onlyReasoning && !notice)
        notice=@"No final answer was generated. You can review the unfinished reasoning above.";
    t.thinking=NO;
    t.notice=notice;
    [self flush];
}
- (BOOL)textView:(NSTextView *)textView clickedOnLink:(id)link atIndex:(NSUInteger)index {
    NSString *target=[link isKindOfClass:NSURL.class]?[link absoluteString]:link;
    if([target isEqual:@"anees:wiki"]){
        NSString *title=[textView.textStorage attribute:@"AneesTopic" atIndex:index effectiveRange:nil];
        if(title && self.openTopic) self.openTopic(title);
        return YES;
    }
    if([target isEqual:@"qwen:speech"]){
        for(QwenReply *t in turns) if(t.spoken.length && NSLocationInRange(index,t.range)){
            t.showSpeech=!t.showSpeech;
            [self refresh:t follow:NO];
            break;
        }
        return YES;
    }
    if([target isEqual:@"qwen:thought"]){
        for(QwenReply *t in turns) if(NSLocationInRange(index,t.range)){
            t.expanded=!t.expanded;
            [self refresh:t follow:NO];
            break;
        }
        return YES;
    }
    if([target isEqual:@"qwen:copy"]){
        NSString *code=[textView.textStorage attribute:markdown::codeSource atIndex:index effectiveRange:nil];
        if(code){
            [NSPasteboard.generalPasteboard clearContents];
            [NSPasteboard.generalPasteboard setString:code forType:NSPasteboardTypeString];
        }
        return YES;
    }
    // Only explicit clicks on web links admitted by the renderer go to macOS.
    return ![link isKindOfClass:NSURL.class];
}
@end
