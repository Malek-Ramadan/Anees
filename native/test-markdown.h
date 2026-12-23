// UI regression checks, invoked explicitly with --check-markdown [sample.md].
// Never read or overwrite the user's clipboard here.
@implementation LocalChat (MarkdownChecks)
- (BOOL)checkMarkdown:(NSString *)sample {
    auto check=[](bool ok,const char *why){
        if(!ok) throw runtime_error(why);
    };
    auto picture=[&](NSString *path){
        auto root=window.contentView;
        root.layer.backgroundColor=NSColor.windowBackgroundColor.CGColor;
        [root layoutSubtreeIfNeeded];
        [chat.layoutManager ensureLayoutForTextContainer:chat.textContainer];
        [chat scrollPoint:NSZeroPoint];
        [root displayIfNeeded];
        auto rep=[root bitmapImageRepForCachingDisplayInRect:root.bounds];
        [root cacheDisplayInRect:root.bounds toBitmapImageRep:rep];
        auto data=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        check([data writeToFile:path atomically:YES],"Could not save Markdown screenshot");
    };
    welcome.hidden=YES;
    copy.enabled=YES;
    [window setContentSize:NSMakeSize(850,900)];
    [window.contentView layoutSubtreeIfNeeded];
    [transcript begin:@"Show me the results and a Python example." thinking:YES];
    [transcript push:@"Private to the **reasoning** section." endsThinking:NO];
    [transcript push:@"" endsThinking:YES];
    [transcript push:@"## Race results\n\n**Seven" endsThinking:NO];
    [transcript flush];
    [transcript push:@" races** are enough. Keep the *fastest two* from the final group.\n\n"
                      "1. Race five groups.\n2. Compare the five winners.\n   - Keep `A2`, `A3`, `B1`, `B2` and `C1`.\n"
                      "3. Race the remaining candidates.\n\n"
                      "| Stage | Races | Result |\n| :--- | ---: | :--- |\n"
                      "| Groups | 5 | Five winners |\n| Championship | 1 | Fastest horse |\n| Final | 1 | Second and third |\n\n"
                      "```python\ndef podium(winner, finalists):\n    return [winner, *finalists[:2]]\n" endsThinking:NO];
    [transcript flush];
    [transcript push:@"```\n\n> A horse can be eliminated once three faster horses are known." endsThinking:NO];
    [transcript finish:nil];
    auto first=transcript.current;
    check([chat.string containsString:@"Seven races"] && ![chat.string containsString:@"**"] &&
          ![chat.string containsString:@"```"] && ![chat.string containsString:@"Private to"],"Streaming or reasoning split");
    NSRange loc=[chat.string rangeOfString:@"Seven races"];
    auto font=(NSFont *)[chat.textStorage attribute:NSFontAttributeName atIndex:loc.location effectiveRange:nil];
    check([NSFontManager.sharedFontManager weightOfFont:font]>[NSFontManager.sharedFontManager weightOfFont:[NSFont systemFontOfSize:15.5]],
          "Bold font missing");
    loc=[chat.string rangeOfString:@"Copy code"];
    check(loc.location!=NSNotFound && [[chat.textStorage attribute:markdown::codeSource atIndex:loc.location effectiveRange:nil]
        isEqual:@"def podium(winner, finalists):\n    return [winner, *finalists[:2]]\n"],"Incorrect code source");
    auto rendered=markdown::render(first.source,false);
    auto plain=markdown::plain(rendered);
    check([plain containsString:@"Groups\t5\tFive winners"] && ![plain containsString:@"Copy code"] &&
          [plain containsString:@"\n    return [winner, *finalists[:2]]"],"Copy content mismatch");
    check([rendered RTFFromRange:{0,rendered.length} documentAttributes:@{}].length,"Missing RTF");
    picture(@"build-native/markdown.png");
    [window setContentSize:NSMakeSize(680,650)];
    window.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    [window.effectiveAppearance performAsCurrentDrawingAppearance:^{
        picture(@"build-native/markdown-small.png");
    }];
    window.appearance=nil;
    [transcript begin:@"Literal **prompt**" thinking:NO];
    [transcript push:@"Second **answer**" endsThinking:NO];
    [transcript flush];
    for(unsigned i=0;i<2;i++){
        id link=[chat.textStorage attribute:NSLinkAttributeName atIndex:first.range.location effectiveRange:nil];
        [chat clickedOnLink:link atIndex:first.range.location];
        check([chat.string containsString:@"Private to"]==(i==0),"Disclosure state");
    }
    [transcript push:@" continues.\n\nمرحبًا **بالعالم**" endsThinking:NO];
    [transcript finish:nil];
    check([chat.string containsString:@"Literal **prompt**"] && [chat.string containsString:@"Second answer continues."] &&
          [chat.string containsString:@"مرحبًا بالعالم"],"Turn ranges or UTF-8");
    auto unsafe=markdown::render(@"[file](file:///tmp/file) [script](javascript:alert) ![alt](https://example.com/image)");
    [unsafe enumerateAttributesInRange:{0,unsafe.length} options:0 usingBlock:^(NSDictionary *attrs,NSRange,BOOL *){
        check(!attrs[NSLinkAttributeName] && !attrs[NSAttachmentAttributeName] && !attrs[@"NSImageURL"],"Untrusted action");
    }];
    [transcript reset];
    [transcript begin:@"Incomplete reply" thinking:YES];
    [transcript push:@"**Working**\n\n- first\n- second" endsThinking:NO];
    [transcript finish:nil];
    check([chat.string containsString:@"No final answer"] && transcript.current.source.length,"Missing incomplete reply");
    if(sample.length){
        [transcript reset];
        [window setContentSize:NSMakeSize(850,960)];
        [transcript begin:@"Find the fastest three of 25 horses using five lanes." thinking:NO];
        [transcript push:sample endsThinking:NO];
        [transcript finish:nil];
        check([transcript.current.source isEqual:sample],"Source text changed");
        [chat.layoutManager ensureLayoutForTextContainer:chat.textContainer];
        check(NSMaxY(chat.visibleRect)>=NSHeight(chat.bounds)-40,"Stream did not follow the end");
        picture(@"build-native/reply-preview.png");
        auto reply=markdown::render(sample,false);
        auto data=[reply RTFFromRange:{0,reply.length} documentAttributes:@{}];
        check([data writeToFile:@"build-native/reply-preview.rtf" atomically:YES],"Could not save RTF");
        NSLog(@"Rendered %lu characters as %lu formatted characters",sample.length,reply.length);
    }
    NSLog(@"Passed Markdown, streaming, disclosure, multiple turns, copy, and link checks");
    return YES;
}
@end
