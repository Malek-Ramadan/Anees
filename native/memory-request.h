#pragma once
#import <Foundation/Foundation.h>

namespace q4 {
// Only inspect the current typed message. nil means ordinary chat, an empty
// string asks the user to review a fact, otherwise return the original text.
static inline NSString *memoryRequest(NSString *message) {
    auto space=NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSString *text=[message stringByTrimmingCharactersInSet:space];
    if(!text.length) return nil;
    static auto command=[NSRegularExpression regularExpressionWithPattern:
        @"(?i)^(?:(?:please|kindly)[,\\s]+)?"
         "(?:(can|could|would|will)\\s+you\\s+(?:please\\s+)?|"
         "i(?:\\s+(?:want|need)|(?:['’]d| would) like)\\s+you\\s+to\\s+)?"
         "(?:remember|keep\\s+in\\s+mind|(?:save|store|add|keep)\\s+(?:(?:this|that|it)\\s+)?"
         "(?:in|to)\\s+(?:(?:your|my|long-term)\\s+)?memory|"
         "(?:(?:من فضلك|لو سمحت|ممكن)[،\\s]+)?(?:تذكر|تذكّر|افتكر|إفتكر|احفظ|إحفظ|خلي في بالك))"
         "(?=$|[\\s:：,،.!?؟—-])" options:0 error:nil];
    auto match=[command firstMatchInString:text options:0 range:{0,text.length}];
    if(!match){
        // Also accept a separate trailing request, e.g. “I like tea. Please remember that.”
        NSRange suffix=[text rangeOfString:@"(?i)(?:[.,!،]\\s+|\\n+)(?:please\\s+)?(?:remember (?:that|this|it)|"
            "save (?:that|this|it) (?:in|to) (?:your )?memory|افتكر ده|تذكر ذلك)[.!]?$"
            options:NSRegularExpressionSearch];
        if(suffix.location==NSNotFound || !suffix.location) return nil;
        return [[text substringToIndex:suffix.location] stringByTrimmingCharactersInSet:space];
    }

    NSString *rest=[[text substringFromIndex:NSMaxRange(match.range)] stringByTrimmingCharactersInSet:space];
    if([rest rangeOfString:@"(?i)^(?:when|where|who|how|what|which|why|if|whether|to|متى|لما|فين|امتى|ماذا|كيف)\\b"
                   options:NSRegularExpressionSearch].location!=NSNotFound) return nil;
    if([rest rangeOfString:@"(?i)^(?:this|that|it|my (?:last|previous) message|this for later|ذلك)[.!?؟]?$"
                   options:NSRegularExpressionSearch].location!=NSNotFound) return @"";
    // Distinguish a request to recall a name from a request to save one.
    bool polite=[match rangeAtIndex:1].location!=NSNotFound;
    bool question=[rest hasSuffix:@"?"] || [rest hasSuffix:@"؟"];
    if((polite || question) &&
       [rest rangeOfString:@"(?i)^(?:that\\s|this\\s*[:：]|[:：]|I\\s|we\\s)|\\b(?:is|are|am)\\b"
                    options:NSRegularExpressionSearch].location==NSNotFound) return nil;
    if(polite && question){
        rest=[rest substringToIndex:rest.length-1];
    }
    rest=[rest stringByReplacingOccurrencesOfString:
        @"(?i)^(?:(?:that|[اإأ]ن(?:ي)?(?=\\s)|في (?:ذاكرتك|الذاكرة))\\b|"
         "(?:this(?: fact| for later)?|it|ده|هذا)(?=\\s*[:：,،.!—-]|$))?\\s*[:：,،—-]?\\s*"
        withString:@"" options:NSRegularExpressionSearch range:{0,rest.length}];
    if([rest rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet].location==NSNotFound) return @"";
    return [rest stringByTrimmingCharactersInSet:space];
}
} // namespace q4
