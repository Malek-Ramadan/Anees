#pragma once
#include "markdown.h"

namespace citations {
using namespace markdown;
static NSAttributedString *answer(NSString *body, NSArray<NSDictionary *> *sources){
    if(!sources.count) return render(body);
    Rich *out=[render(body) mutableCopy];
    // A page or generated Markdown must not be able to change a citation target.
    [out enumerateAttribute:NSLinkAttributeName inRange:{0,out.length} options:0
        usingBlock:^(id value,NSRange range,BOOL *){
            if([value isKindOfClass:NSURL.class])
                [out removeAttribute:NSLinkAttributeName range:range];
        }];
    static NSRegularExpression *refs=[NSRegularExpression regularExpressionWithPattern:@"\\[([1-9][0-9]?)\\]" options:0 error:nil];
    for(NSTextCheckingResult *m in [refs matchesInString:out.string options:0 range:{0,out.length}]){
        NSUInteger n=[[out.string substringWithRange:[m rangeAtIndex:1]] integerValue];
        if(n>sources.count) continue;
        NSFont *font=[out attribute:NSFontAttributeName atIndex:m.range.location effectiveRange:nil];
        if(font.isFixedPitch) continue;
        auto row=sources[n-1];
        NSURL *url=[NSURL URLWithString:row[@"url"]];
        if(url) [out addAttributes:@{NSLinkAttributeName:url,NSToolTipAttributeName:row[@"url"]} range:m.range];
    }
    return out;
}
static NSAttributedString *list(NSString *summary,NSArray<NSDictionary *> *sources){
    auto out=[Rich new];
    [out appendAttributedString:markdown::label(summary?:@"Sources",NSColor.secondaryLabelColor,8)];
    NSUInteger index=0;
    for(NSDictionary *row in sources){
        ++index;
        NSURL *url=[NSURL URLWithString:row[@"url"]];
        if(!url.host.length) continue;
        NSString *suffix=[row[@"kind"] isEqual:@"Snippet"]?@"  ·  Search snippet":@"";
        NSString *s=[NSString stringWithFormat:@"[%lu]  %@%@  —  %@\n",index,url.host,suffix,row[@"title"]];
        Rich *entry=[text(s,[NSFont systemFontOfSize:13 weight:NSFontWeightMedium],
                         NSColor.linkColor,paragraph(0,5)) mutableCopy];
        [entry addAttributes:@{NSLinkAttributeName:url,NSToolTipAttributeName:row[@"url"]} range:{0,s.length-1}];
        [out appendAttributedString:entry];
    }
    return out;
}
} // namespace citations
