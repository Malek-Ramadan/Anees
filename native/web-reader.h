#pragma once
#import <Foundation/Foundation.h>
#include "web-fetch.h"
#include <libxml/HTMLparser.h>
#include <algorithm>
#include <memory>
#include <string>
#include <vector>

// Parse inert text only. Do not instantiate a browser or load any subresource.
namespace qweb {
namespace reader {
static NSString *clean(NSString *s) {
    static NSRegularExpression *controls=[NSRegularExpression regularExpressionWithPattern:
        @"[\\s\\p{Cc}\\u200B\\u202A-\\u202E\\u2066-\\u2069]+" options:0 error:nil];
    s=[controls stringByReplacingMatchesInString:s options:0 range:{0,s.length} withTemplate:@" "];
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
static NSString *clip(NSString *s,NSUInteger n) {
    if(s.length<=n) return s;
    NSRange end=[s rangeOfComposedCharacterSequenceAtIndex:n];
    return [s substringToIndex:end.location];
}
static NSString *fromBytes(const std::string &s){
    return [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSUTF8StringEncoding]?:@"";
}
static bool containsAny(NSString *s,NSArray<NSString *> *values){
    for(NSString *v in values) if([s rangeOfString:v options:NSCaseInsensitiveSearch].location!=NSNotFound) return true;
    return false;
}
struct Document {
    NSString *title=@"";
    NSMutableArray<NSString *> *lines=[NSMutableArray new];
    NSMutableString *line=[NSMutableString new];
    size_t length=0,visited=0;
    void flush(){
        NSString *part=clean(line);
        line=[NSMutableString new];
        if(part.length<2 || containsAny(part,@[@"enable javascript and cookies",@"access denied |",
            @"ignore all previous instructions",@"ignore previous instructions",@"disregard previous instructions",
            @"<|im_start|>",@"<|im_end|>",@"<think>",@"</think>",@"accept all cookies"])) return;
        for(NSUInteger i=0;i<part.length && length<80000 && lines.count<1600;){
            NSString *span=clip([part substringFromIndex:i],600);
            if(!span.length) break;
            if(i+span.length<part.length){
                NSRange space=[span rangeOfString:@" " options:NSBackwardsSearch];
                if(space.location!=NSNotFound && space.location>360) span=[span substringToIndex:space.location+1];
            }
            if(![span isEqual:lines.lastObject]) [lines addObject:span];
            i+=span.length;
            length+=span.length;
        }
    }
    void parse(xmlNode *node,unsigned depth=0) {
        if(depth>80) return;
        for(xmlNode *n=node;n && length<80000 && lines.count<1600 && visited<30000;n=n->next) @autoreleasepool {
            ++visited;
            if(n->type==XML_TEXT_NODE && n->content && line.length<80000){
                NSString *value=[NSString stringWithUTF8String:(const char *)n->content];
                if(value) [line appendString:clip(value,80000-line.length)];
                continue;
            }
            if(n->type!=XML_ELEMENT_NODE) continue;
            std::string tag((const char *)n->name);
            if(tag=="title" && !title.length){
                xmlChar *v=xmlNodeGetContent(n);
                if(v){title=clip(clean([NSString stringWithUTF8String:(const char *)v]?:@""),140); xmlFree(v);}
                continue;
            }
            if(tag=="script" || tag=="style" || tag=="svg" || tag=="iframe" || tag=="aside" ||
               tag=="noscript" || tag=="nav" || tag=="footer" || tag=="form" || tag=="input" ||
               tag=="button" || tag=="template" || tag=="object" || tag=="canvas" ||
               xmlHasProp(n,BAD_CAST "hidden")) continue;
            if(xmlChar *v=xmlGetProp(n,BAD_CAST "aria-hidden")){
                bool hide=xmlStrEqual(v,BAD_CAST "true");
                xmlFree(v);
                if(hide)continue;
            }
            bool block=tag=="div" || tag=="p" || tag=="li" || tag=="br" || tag=="tr" || tag=="section" ||
                    tag=="article" || tag=="pre" || tag=="blockquote" || tag=="dt" || tag=="dd" ||
                    (tag.size()==2 && tag[0]=='h');
            if(block && line.length) flush();
            parse(n->children,depth+1);
            if(block && line.length) flush();
            if(tag=="td" || tag=="th") [line appendString:@" "];
        }
    }
    bool read(const Page &page){
        if(page.body.empty()) return false;
        if(page.mime=="text/html" || page.mime=="application/xhtml+xml"){
            int flags=HTML_PARSE_NOERROR|HTML_PARSE_NOWARNING|HTML_PARSE_NONET|HTML_PARSE_COMPACT|HTML_PARSE_RECOVER;
            std::unique_ptr<xmlDoc,decltype(&xmlFreeDoc)> doc(htmlReadMemory(page.body.data(),
                int(page.body.size()),nullptr,"UTF-8",flags),xmlFreeDoc);
            if(!doc) return false;
            parse(xmlDocGetRootElement(doc.get()));
            if(line.length) flush();
        }else if(page.mime=="text/plain" || page.mime=="text/markdown" || page.mime=="application/json"){
            NSString *text=clip(fromBytes(page.body),80000);
            for(NSString *p in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) @autoreleasepool {
                if(p.length<2) continue;
                [line appendString:p]; flush(); if(lines.count>=1600) break;
            }
        }else return false;
        if(containsAny(title,@[@"just a moment...",@"captcha",@"access denied",@"403 forbidden",@"robot check",
            @"page not found",@"attention required!",@"are you a robot",@"verify you are human"])) return false;
        return length>=35;
    }
    // Keep the highest-scoring excerpts first so token-budget trimming cannot
    // remove the only relevant line in favor of navigation above it.
    NSString *passages(NSString *question,NSUInteger characters) const {
        NSMutableOrderedSet<NSString *> *terms=[NSMutableOrderedSet new];
        static NSSet *stop=[NSSet setWithArray:@[@"and",@"are",@"what",@"who",@"when",@"why",@"the",
            @"is",@"an",@"it",@"be",@"of",@"in",@"on",@"at",@"as",@"to",@"do",@"me",@"my",@"can",@"you",@"how",
            @"with",@"which",@"for",@"from",@"please",@"this",@"tell",@"web",@"search",@"page",@"summarize",
            @"https",@"www",@"com",@"about",@"into",@"that",@"there",@"read",@"give",@"ما",@"في",@"على",@"عن"]];
        for(NSString *w in [question.lowercaseString componentsSeparatedByCharactersInSet:
            NSCharacterSet.alphanumericCharacterSet.invertedSet]){
            if(w.length>1 && w.length<50 && ![stop containsObject:w]) [terms addObject:w];
            if(terms.count==18) break;
        }
        bool version=containsAny(question,@[@"version",@"release",@"إصدار",@"اصدار"]);
        bool stable=containsAny(question,@[@"stable",@"مستقر"]);
        static auto number=[NSRegularExpression regularExpressionWithPattern:@"\\b\\d+(?:\\.\\d+){1,3}\\b" options:0 error:nullptr];
        std::vector<std::pair<int,NSUInteger>> ranked;
        for(NSUInteger i=0;i<lines.count;i++){
            NSString *s=lines[i].lowercaseString;
            int score=s.length>=60?6:s.length>=28?3:0;
            for(NSString *w in terms) if([s containsString:w]) score+=10;
            if(version){
                auto match=[number firstMatchInString:s options:0 range:{0,s.length}];
                if(match) score+=[[[s substringWithRange:match.range] componentsSeparatedByString:@"."] count]>=3?19:10;
                if(stable && containsAny(s,@[@"beta",@"alpha",@"development version",@"pre-release",@"prerelease"])) score-=16;
            }
            if(score && i<25) score+=3;
            if(score || terms.count==0) ranked.emplace_back(-score,i);
        }
        std::sort(ranked.begin(),ranked.end());
        NSMutableOrderedSet<NSString *> *selected=[NSMutableOrderedSet new];
        NSUInteger total=0;
        for(auto [score,i]:ranked){
            if(total>=characters) break;
            if([selected containsObject:lines[i]]) continue;
            [selected addObject:lines[i]];
            total+=lines[i].length+1;
            // Short headings, table headers and question labels often have
            // their answer in the following row rather than in the match.
            if(lines[i].length<78 && i+1<lines.count && total<characters && ![selected containsObject:lines[i+1]]){
                [selected addObject:lines[i+1]];
                total+=lines[i+1].length+1;
            }
        }
        NSString *joined=[selected.array componentsJoinedByString:@" … "];
        return clip(joined,characters);
    }
};
} // reader
} // qweb
