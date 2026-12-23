#pragma once
#import <Foundation/Foundation.h>
#include "web-fetch.h"
#include <libxml/HTMLparser.h>
#include <set>
#include <vector>

namespace qweb {
struct Hit { std::string title,url,snippet; };

namespace discovery {
static inline std::string encode(const std::string &bytes){
    const char *hex="0123456789ABCDEF";
    std::string value;
    for(unsigned char c:bytes){
        if((c>='A' && c<='Z') || (c>='a' && c<='z') || (c>='0' && c<='9') ||
           c=='-' || c=='.' || c=='_' || c=='~') value+=c;
        else {value+='%'; value+=hex[c>>4]; value+=hex[c&15];}
    }
    return value;
}
static inline std::string primary(const std::string &query){
    NSString *topic=[[NSString alloc] initWithBytes:query.data() length:query.size() encoding:NSUTF8StringEncoding];
    bool news=topic && [topic rangeOfString:@"\\b(?:news|(?:ال)?[أا]خبار)\\b"
                                 options:NSRegularExpressionSearch|NSCaseInsensitiveSearch].location!=NSNotFound;
    return "https://html.duckduckgo.com/html/?q="+encode(query)+(news?"&df=w":"");
}
static inline NSString *read(xmlChar *value){
    if(!value) return @"";
    NSString *plain=[NSString stringWithUTF8String:(const char *)value];
    xmlFree(value);
    return plain?:@"";
}
static inline std::string text(NSString *value,NSUInteger limit){
    static auto whitespace=[NSRegularExpression regularExpressionWithPattern:
        @"[\\s\\p{Cc}\\u200B\\u202A-\\u202E\\u2066-\\u2069]+" options:0 error:nil];
    value=[whitespace stringByReplacingMatchesInString:value options:0 range:{0,value.length} withTemplate:@" "];
    value=[value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if(value.length>limit) value=[value substringToIndex:[value rangeOfComposedCharacterSequenceAtIndex:limit].location];
    return value.UTF8String?:"";
}

static inline std::string destination(NSString *href){
    if([href hasPrefix:@"//"]) href=[@"https:" stringByAppendingString:href];
    if([href hasPrefix:@"/l/?"]) href=[@"https://duckduckgo.com" stringByAppendingString:href];
    if(!publicURL(href.UTF8String?:"")) return {};
    auto parts=[NSURLComponents componentsWithString:href];
    if(([parts.host.lowercaseString isEqual:@"duckduckgo.com"] ||
        [parts.host.lowercaseString hasSuffix:@".duckduckgo.com"]) && [parts.path isEqual:@"/l/"]){
        for(NSURLQueryItem *item in parts.queryItems)
            if([item.name isEqual:@"uddg"] && item.value.length){
                if(!publicURL(item.value.UTF8String?:"")) return {};
                parts=[NSURLComponents componentsWithString:item.value];
                break;
            }
    }
    NSString *host=parts.host.lowercaseString;
    if(!host.length || [host isEqual:@"duckduckgo.com"] || [host hasSuffix:@".duckduckgo.com"] ||
       [host hasSuffix:@".search.yahoo.com"] || parts.user || parts.password) return {};
    parts.fragment=nil;
    parts.host=host;
    std::string url=parts.string.UTF8String?:"";
    return publicURL(url)?url:"";
}

struct Results {
    unsigned limit;
    std::vector<Hit> hits;
    std::set<std::string> seen;
    bool pending=false;
    explicit Results(unsigned n):limit(n){}
    void add(NSString *title,NSString *href,NSString *snippet=@""){
        auto url=destination(href),name=text(title,180);
        pending=hits.size()<limit && !url.empty() && !name.empty() && seen.insert(url).second;
        if(pending) hits.push_back({name,url,text(snippet,700)});
    }
    // The public non-JavaScript layouts put the snippet after its title.
    void walk(xmlNode *n,unsigned depth=0){
        if(depth>80) return;
        for(;n && (pending || hits.size()<limit);n=n->next){
            if(n->type!=XML_ELEMENT_NODE) continue;
            NSArray *classes=[read(xmlGetProp(n,BAD_CAST "class")) componentsSeparatedByString:@" "];
            if([classes containsObject:@"result--ad"] || [classes containsObject:@"result--sponsored"]){
                pending=false;
                continue;
            }
            if([classes containsObject:@"result__a"] || [classes containsObject:@"result-link"])
                add(read(xmlNodeGetContent(n)),read(xmlGetProp(n,BAD_CAST "href")));
            else if([classes containsObject:@"s-title"]){
                auto a=xmlFirstElementChild(n);
                if(a && xmlStrEqual(a->name,BAD_CAST "a"))
                    add(read(xmlNodeGetContent(a)),read(xmlGetProp(a,BAD_CAST "href")));
            }else if([classes containsObject:@"result__snippet"] || [classes containsObject:@"result-snippet"] ||
                     [classes containsObject:@"s-desc"]){
                if(pending) hits.back().snippet=text(read(xmlNodeGetContent(n)),700);
                pending=false;
            }else walk(n->children,depth+1);
        }
    }
    void html(const std::string &body){
        auto flags=HTML_PARSE_NONET|HTML_PARSE_NOERROR|HTML_PARSE_NOWARNING|HTML_PARSE_RECOVER|HTML_PARSE_COMPACT;
        std::unique_ptr<xmlDoc,decltype(&xmlFreeDoc)> doc(
            htmlReadMemory(body.data(),int(body.size()),nullptr,"UTF-8",flags),xmlFreeDoc);
        pending=false;
        if(doc) walk(xmlDocGetRootElement(doc.get()));
    }
    // Yahoo's public news feed can return its HTML search layout or RSS.
    void news(const std::string &body){
        if(body.find("<rss")==std::string::npos){html(body); return;}
        if(body.find("<!DOCTYPE")!=std::string::npos || body.find("<!ENTITY")!=std::string::npos) return;
        auto flags=XML_PARSE_NONET|XML_PARSE_NOERROR|XML_PARSE_NOWARNING;
        std::unique_ptr<xmlDoc,decltype(&xmlFreeDoc)> doc(
            xmlReadMemory(body.data(),int(body.size()),nullptr,"UTF-8",flags),xmlFreeDoc);
        auto root=doc?xmlDocGetRootElement(doc.get()):nullptr;
        if(!root || !xmlStrEqual(root->name,BAD_CAST "rss")) return;
        auto channel=xmlFirstElementChild(root);
        if(!channel || !xmlStrEqual(channel->name,BAD_CAST "channel")) return;
        for(auto item=channel->children;item && hits.size()<limit;item=item->next){
            if(!xmlStrEqual(item->name,BAD_CAST "item")) continue;
            NSString *title=@"",*url=@"",*snippet=@"";
            for(auto child=item->children;child;child=child->next){
                if(xmlStrEqual(child->name,BAD_CAST "title")) title=read(xmlNodeGetContent(child));
                if(xmlStrEqual(child->name,BAD_CAST "link")) url=read(xmlNodeGetContent(child));
                if(xmlStrEqual(child->name,BAD_CAST "description")) snippet=read(xmlNodeGetContent(child));
            }
            add(title,url,snippet);
        }
    }
};
} // namespace discovery

static inline std::vector<Hit> search(const std::string &query,unsigned count,const std::function<bool()> &cancel){
    if(!count || query.empty()) return {};
    discovery::Results results(count);
    bool stopped=false;
    auto cancelled=[&]{return stopped=stopped || (cancel && cancel());};
    // Send the query to just one service if the first search has results.
    // Do not retry challenges, submit forms or fetch scripts.
    try {
        auto page=fetch(discovery::primary(query),cancelled,750000,5000);
        if(page.status==200) results.html(page.body);
    }catch(const std::runtime_error &){ /* Fall back only if still active. */ }
    if(results.hits.empty() && !cancelled()){
        auto page=fetch("https://news.search.yahoo.com/rss?p="+discovery::encode(query),cancelled,750000,4000);
        if(page.status==200) results.news(page.body);
    }
    if(cancelled()) throw std::runtime_error("Search cancelled.");
    return std::move(results.hits);
}
} // namespace qweb
