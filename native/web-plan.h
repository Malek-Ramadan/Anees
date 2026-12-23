#pragma once
#import <Foundation/Foundation.h>
#include "web-fetch.h"
#include <string>
#include <vector>

namespace qweb {
enum class Mode { Auto, Search, Deep, Offline };
struct Plan {
    std::string query;
    std::vector<std::string> urls;
    std::string error;
};

namespace planner {
static inline bool has(NSString *s, NSString *pattern) {
    return [s rangeOfString:pattern options:NSRegularExpressionSearch|NSCaseInsensitiveSearch].location!=NSNotFound;
}
static inline NSString *fold(NSString *s) {
    NSString *lower=[[s.precomposedStringWithCompatibilityMapping stringByFoldingWithOptions:NSDiacriticInsensitiveSearch
        locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]] lowercaseString];
    // Apple keeps hamza on the letter alef for diacritic-insensitive folding.
    return [lower stringByReplacingOccurrencesOfString:@"[أإآٱ]" withString:@"ا"
        options:NSRegularExpressionSearch range:{0,lower.length}];
}

static inline bool localOnly(NSString *s) {
    s=[s stringByReplacingOccurrencesOfString:@"\\s+" withString:@" " options:NSRegularExpressionSearch range:{0,s.length}];
    return has(s,@"\\b(?:offline|local(?:ly)? only|no (?:web|internet|browsing|search|online|external)|"
        "without (?:using |accessing |doing )?(?:the |a |any )?(?:web|internet|external|online|search\\w*|brows\\w*|going online|looking (?:it |this |that )?up)|"
        "(?:do not|don['’]?t|never|avoid|skip) (?:use |using |access |accessing |go |the |any |a )*"
        "(?:web|internet|online|external|search\\w*|brows\\w*|look\\w* (?:it |this |that )?up|visit\\w*|open\\w* (?:this|the) (?:url|link))|"
        "(?:your (?:own )?knowledge|the (?:text|information) (?:below|above)) only)\\b|"
        "(?:لا |بدون |من غير (?:ما )?|بلا |ما |مت)(?:تستخدم |استخدام |ال)?(?:ال)?(?:بحث|تبحث|تدور|انترنت|نت\\b|ويب|تصفح|تتصفح|سيرش)|"
        "محليا فقط|من معلوماتك فقط|ماتبحثش|متبحثش|ما تبحثش|لا تتصل بالانترنت|من غير ما (?:تبحث|تدور)");
}

// If a prompt resembles private data, avoid searching even for the remaining words.
static inline bool sensitive(NSString *s) {
    return has(s,@"[@\\p{Cf}]|\\p{N}{6,}|(?:\\p{N}[ ().+-]*){8,}|\\b(?:\\d{1,3}\\.){3}\\d{1,3}\\b|"
        "\\b[a-z0-9_]{24,}\\b|\\b(?:password\\w*|passphrase|passcode|secret\\w*|bearer|authorization|cookie|"
        "credentials?|api[ _-]?key|token is|token[ :=]+(?=\\S*\\d)|(?:access|refresh|auth)[ _-]?token|private[ _-]?key|ssh|otp|akia[0-9a-z]+)\\b|"
        "(?:sk-|gh[pousr]_|hf_|xox[baprs]-)[\\w-]{5,}|كلم[هة] (?:السر|المرور)|مفتاح خاص|رمز (?:التحقق|الدخول)");
}

static inline bool privateText(NSString *s) {
    return sensitive(s) || has(s,@"[\\x60{};=<>\\\\|~]|(?:^|\\s)(?:\\.\\.?/|/\\S)|[\\w.-]+/[\\w.-]+/|\\w+\\([^)]*\\)|"
        "\\.(?:py|swift|mm|cpp|txt|md|json|csv|xlsx?|docx?|pdf|log|env|pem|plist|js|ts|local|lan|corp|internal)\\b|"
        "\\b(?:i|we|my|mine|our|ours|near me|personal|private|internal|confidential|intranet|localhost|"
        "patient|diagnosis|medical record|bank account|passport|ssn|credit card|birthday|birth date|date of birth|"
        "home address|phone number|email address|dob|employer|salary|employee|customer|client id|invoice|order number|"
        "attached|attachment|uploaded|directory|clipboard|previous (?:message|chat)|this (?:chat|file|project|conversation)|"
        "traceback|exception|stderr|stdout|stack trace|logs?|runtimeerror|fatal|git diff|sudo|curl)\\b|"
        "بياناتي|حسابي|منزلي|اسم[ىي]\\b|ملفي|مشروعي|كودي|شركتي|عنواني|هاتفي|بريدي|رقمي|موقعي|سرية|خاص[هة] بي|"
        "رقم (?:الهاتف|الحساب|البطاق[هة]|الجواز)|الملف المرفق|هذه المحادث[هة]");
}

static inline bool requested(NSString *s) {
    return has(s,@"^(?:(?:please|can you|could you|would you|kindly)\\s+)*(?:search|browse|google|look up|research|"
        "find (?:me )?(?:sources|information|articles|papers)|verify (?:online|with sources))\\b|"
        "\\b(?:search (?:the )?(?:web|internet|online|for)|web search|find online|browse (?:the )?(?:web|internet)|"
        "check online|look (?:it )?up online|fact[- ]check|cite (?:your )?sources|with (?:links|sources|citations))\\b|"
        "ابحث|بحث على|دور(?:لي| لي)? (?:على|عن)|شوف(?:لي| لي)? على النت|تصفح|مصادر موثوق[هة]|مع (?:ال)?مصادر");
}

// A public software reference plus an information request is enough for
// Auto. A name or "tell me more" alone is ambiguous and stays on the Mac.
static inline bool softwareQuestion(NSString *s) {
    return has(s,@"\\b(?:open[\\s‐‑-]+source|github|pypi|npm package|public (?:repository|software)|"
                  "llm (?:tool|app|engine)|official documentation)\\b|مفتوح[هة]? المصدر|جيت هب") &&
           has(s,@"\\b(?:(?:info(?:rmation)?|details?|overview|background) (?:about|on|of)|"
                  "tell (?:me |us )?(?:more )?about|what (?:is|are|does)|what['’]s|how (?:does|do)|"
                  "explain|describe|compare|learn more about)\\b|معلومات عن|تفاصيل عن|ما (?:هو|هي)|ايه|اشرح|قارن");
}

static inline bool changing(NSString *s) {
    return has(s,@"\\b(?:latest|recent(?:ly)?|newest|up[- ]to[- ]date|today['’]?s?|tonight|tomorrow|yesterday|"
        "this (?:week|month|year|season)|now|currently|breaking|news|forecast|weather|temperature in|"
        "prices?|stock (?:price|quote)|exchange rates?|market cap|standings|fixtures?|live scores?|release notes|"
        "current (?!flow|density|electricity|through|in a circuit|law|loop|source)|"
        "who won|latest version|next match|trading at|live (?:results?|updates?)|"
        "(?:who is|who['’]s) (?:the )?(?:president|prime minister|mayor|ceo|governor)|"
        "when (?:is|does) (?:the )?next|(?:usd|eur|gbp|egp|btc|eth) (?:to|in) (?:usd|eur|gbp|egp|btc|eth))\\b|"
        "(?:اخر |احدث |اخبار|اليوم|النهارده|النهاردة|دلوقتي|الان\\b|حاليا|الحالي[هة]?\\b|الجديد[هة]?\\b|"
        "هذا (?:الاسبوع|الشهر|العام)|امس|غدا|بكر[هة]|الطقس|حالة الجو|درج[هة] الحرار[هة]|"
        "سعر |اسعار|نتيج[هة] (?:مبارا[هة]|المبارا[هة])|موعد (?:مبارا[هة]|المبارا[هة])|من هو رئيس)");
}

static inline bool localTask(NSString *s) {
    return has(s,@"\\b(?:rewrite|rephrase|translate|proofread|draft|write|compose|brainstorm|fiction|poem|"
        "summari[sz]e (?:this|the following)|edit (?:my|this)|debug|refactor|implement|generate (?:a |some )?code|"
        "binary search|search algorithm|search (?:this|these|in the text)|price elasticity|current (?:time|date|directory|working|thread|context|prompt|code|class|selection)|"
        "(?:help me|answer|start|continue|finish|do it|do that|do this) (?:right )?now|"
        "today['’]?s date|what (?:day|date|time) is it|how (?:do|can) (?:you|computers) search|how to search|"
        "how (?:does|do) (?:a |the )?(?:web )?search|how (?:does|do) (?:electric )?current)\\b|"
        "اكتب|ترجم|اعد صياغ|لخص (?:هذا|النص)|صحح|برمج|تاريخ اليوم|الساع[هة] كام|بحث ثنائي");
}

// Reject all links if any one is unsafe. Never derive a text query from URL content.
static inline NSString *link(NSString *raw) {
    auto u=[NSURLComponents componentsWithString:raw];
    if(!u || ![u.scheme.lowercaseString isEqual:@"https"] || !u.host.length || u.user || u.password ||
       [raw containsString:@"\\"] || raw.length>1024) return nil;
    u.fragment=nil;
    NSMutableArray *query=[NSMutableArray array];
    for(NSURLQueryItem *item in u.queryItems) {
        NSString *key=fold(item.name);
        if(has(key,@"token|session|pass|secret|key|auth|sign|credential|cookie|mail|user|address|phone|jwt|"
                   "^(?:sid|sig|code|state|sso|access|hash|nonce|redirect|callback|url|referrer)$")) return nil;
        if([key hasPrefix:@"utm_"] || [@[@"fbclid",@"gclid",@"msclkid"] containsObject:key]) continue;
        if(item.value && (privateText(fold(item.value)) || [item.value containsString:@"://"])) return nil;
        [query addObject:item];
    }
    if(u.query) u.queryItems=query.count?query:nil;
    NSString *decoded=u.string.stringByRemovingPercentEncoding;
    if(!decoded || [decoded containsString:@"%"] || [decoded containsString:@"\\"] ||
       sensitive(fold(decoded)) || has(decoded,@"[\\p{Cc}]|/(?:login|signin|invite|reset|private|account|oauth|auth)/")) return nil;
    return u.string && publicURL(u.string.UTF8String) ? u.string : nil;
}

static inline NSString *topic(NSString *s,bool software=false) {
    static auto words=[NSRegularExpression regularExpressionWithPattern:
        @"[\\p{L}\\p{M}\\p{N}]+(?:[.-][\\p{L}\\p{M}\\p{N}]+)*(?:\\+\\+|#)?" options:0 error:nullptr];
    static auto filler=[NSSet setWithArray:[@"a an and are about as at be by can could do does did find for from give google how in is "
        "it its of on or please kindly me my tell show search browse online web internet look up research sources citation citations "
        "source links cite the this that these those what when where which who why with would you your explain answer summarize "
        "provide check verify using use relevant reliable want get via need share include s "
        "ابحث بحث دور دورلي على عن في لي لو سمحت من فضلك للبحث الويب النت الانترنت عبر ما هو هي هل ممكن "
        "ايه اي اعطني هات اريد عايز قولي قل اخبرني باستخدام المصادر مصادر مع وروابط روابط" componentsSeparatedByString:@" "]];
    NSMutableArray *terms=[NSMutableArray array];
    BOOL subject=NO;
    NSArray *list=[words matchesInString:s options:0 range:NSMakeRange(0,s.length)];
    if(list.count>26) return nil;
    if(software){
        // Use the subject after the request, even if the conversational
        // lead-in has typos. Keep "open source" together through stopword removal.
        s=[s stringByReplacingOccurrencesOfString:
            @"(?i)^(?:[\\p{L}]+\\s+){0,5}(?:information|info|details?|overview|background)\\s+(?:about|on|of)\\s+"
            withString:@"" options:NSRegularExpressionSearch range:{0,s.length}];
        s=[s stringByReplacingOccurrencesOfString:@"(?i)\\bopen[\\s‐‑-]+source\\b" withString:@"open-source"
            options:NSRegularExpressionSearch range:{0,s.length}];
        list=[words matchesInString:s options:0 range:{0,s.length}];
    }
    for(NSTextCheckingResult *match in list) {
        NSString *term=[s substringWithRange:match.range];
        NSString *normalized=fold(term);
        if([filler containsObject:normalized]) continue;
        if(software && [normalized isEqual:@"more"]) continue;
        if(software && [normalized isEqual:@"llm"]) term=@"LLM";
        if(!has(normalized,@"^(?:current|currently|latest|recent|today|now|new|them|there|"
                           "اخر|الان|اليوم|الجديد|احدث|عنه|عنها|ده|هذا)$")) subject=YES;
        [terms addObject:term];
    }
    NSString *result=[terms componentsJoinedByString:@" "];
    return subject && terms.count<=12 && result.length<=100 ? result : nil;
}
} // namespace planner

// Accept only the current user input. No model output, clipboard or transcript access.
static inline Plan plan(NSString *message, Mode mode) {
    if(mode==Mode::Offline || !message.length) return {};
    Plan blocked;
    if(mode!=Mode::Auto) blocked.error="Enter a short public topic or up to four public HTTPS links. Leave out personal data, code and credentials.";
    if(message.length>4096) return blocked;
    NSString *raw=[message stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if(!raw.length) return {};
    NSString *text=planner::fold(raw);
    if(planner::localOnly(text)) return {};
    static auto links=[NSRegularExpression regularExpressionWithPattern:@"(?i)<?\\b[a-z][\\w+.-]*://[^\\s<>\"“”]+>?" options:0 error:nullptr];
    NSRange range=NSMakeRange(0,raw.length);
    auto found=[links matchesInString:raw options:0 range:range];
    if(found.count) {
        if(found.count>4) return blocked;
        NSString *rest=planner::fold([links stringByReplacingMatchesInString:raw options:0 range:range withTemplate:@" "]);
        if(rest.length>180 || planner::privateText(rest)) return blocked;
        if(mode==Mode::Auto && planner::has(rest,@"\\b(?:format|reformat|extract (?:the )?(?:url|host|domain)|encode|write|translate)\\b|ترجم|اكتب")) return {};
        if(mode==Mode::Auto && planner::has(rest,@"[\\p{L}\\p{N}]") &&
           !planner::has(rest,@"\\b(?:read|open|summari[sz]e|check|review|verify|compare|visit|explain|analy[sz]e|"
                                "page|article|source|say|says|about|link|url)\\b|اقرا|افتح|لخص|قارن|راجع|اشرح|المقال|الرابط")) return {};
        NSMutableOrderedSet *unique=[NSMutableOrderedSet orderedSet];
        for(NSTextCheckingResult *m in found) {
            NSString *value=[raw substringWithRange:m.range];
            NSCharacterSet *punct=[NSCharacterSet characterSetWithCharactersInString:@".,!?;:،؟؛’'<>"];
            value=[value stringByTrimmingCharactersInSet:punct];
            while([value hasSuffix:@")"] && [value componentsSeparatedByString:@")"].count>[value componentsSeparatedByString:@"("].count)
                value=[value substringToIndex:value.length-1];
            NSString *url=planner::link(value);
            if(!url) return blocked;
            [unique addObject:url];
        }
        Plan result;
        for(NSString *url in unique) result.urls.emplace_back(url.UTF8String);
        return result;
    }
    if(raw.length>180 || planner::has(text,@"[\\p{Cc}]|://|\\bwww\\.|[?؟!。]\\s*\\S") ||
       planner::privateText(text)) return blocked;
    bool software=planner::softwareQuestion(text);
    if(mode==Mode::Auto && (planner::localTask(text) || (!software && !planner::requested(text) && !planner::changing(text)))) return {};
    NSString *query=planner::topic(raw,software);
    if(!query.length) return blocked;
    return {query.UTF8String, {}, {}};
}
}
