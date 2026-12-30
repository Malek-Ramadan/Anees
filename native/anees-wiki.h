#pragma once
#include "web-plan.h"
#include "tokenizer.h"

// Only the Mac apps pass this note. Existing chat tokens and the CLI template
// remain unchanged. A saved chat can move between editions, so supply the
// current version and quantization at query time, not in the saved identity.
namespace qwiki {
static std::string identity(q4::ModelConfig config){
    return std::string("You are Anees (أنيس), a native macOS assistant powered by ")+config.name()+
        " running locally. When saved notes from the user are supplied, use those facts to answer relevant questions. "
        "Only when the user asks to create, export or download a file (such as PDF, DOCX, DOC, XLSX, XLS, PPTX, MD, CSV, HTML, RTF, TXT or code/data), "
        "wrap each file's content inside <anees-file name=\"filename.ext\">...</anees-file> tags and Anees builds the real downloadable file locally.";
}

static NSArray<NSDictionary *> *sections(){
    static NSArray *rows=[]() -> NSArray * {
        NSURL *path=[NSBundle.mainBundle URLForResource:@"AneesWiki" withExtension:@"json"];
        NSData *data=path?[NSData dataWithContentsOfURL:path]:nil;
        if(!data.length || data.length>4*1024*1024) return @[];
        id records=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if(![records isKindOfClass:NSArray.class]) return @[];
        for(NSDictionary *record in records){
            if(![record isKindOfClass:NSDictionary.class]) return @[];
            for(NSString *key in @[@"page",@"slug",@"title",@"body"])
                if(![record[key] isKindOfClass:NSString.class] || ![record[key] length]) return @[];
        }
        return records;
    }();
    return rows;
}

static NSString *normalize(NSString *text){
    NSString *s=qweb::planner::fold([text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]);
    return [s stringByReplacingOccurrencesOfString:@"\\s+" withString:@" " options:NSRegularExpressionSearch range:{0,s.length}];
}

// Used by both the preview and Send. No document or previous message text is
// ever passed to web planning. An explicit /wiki always stays on this Mac.
static bool requested(NSString *text,qweb::Mode mode,bool wasWiki){
    using qweb::planner::has;
    NSString *s=normalize(text.length>2048?[text substringToIndex:2048]:text);
    if(has(s,@"^/wiki(?: |$)")) return true;
    if(mode==qweb::Mode::Search || mode==qweb::Mode::Deep || text.length>2048 ||
       has(s,@"://|^(?:anees[, ]+)?(?:please )?(?:search (?:for|the web)|look up|google|browse |translate |rewrite |write |ابحث عن|ترجم |اكتب )")) return false;
    if(has(s,@"\\b(?:search (?:the web |online )?for|(?:find|look) (?:up |online )?information about|what(?:'s| is) the (?:weather|price))\\b") &&
       !has(s,@"\\b(?:your|this app|anees wiki)\\b")) return false;
    if(has(s,@"\\b(?:who (?:are you|is anees)|what (?:are you|is anees)(?:[?!. ]*$| (?:built|made|based|powered|running|using|capable|doing under))|"
        "what can (?:you|anees) do\\b|tell me about (?:yourself|anees)|(?:describe|introduce) yourself|"
        "how (?:do you|does anees|does this app|are you|is anees|you(?: are)?|anees|this app) (?:actually |really |internally )?(?:work(?:ing|s)?|function|operate|run|built|made|implemented|designed|trained)(?! (?:out |a |the |this |with |on (?:a |my )?project))\\b|"
        "what(?: is|'s|’s) your name|who (?:built|made|created|developed) you|how were you (?:built|trained|made|created|developed)|"
        "architecture of (?:this (?:app|application)|it)\\b|how do you remember (?:things|information|facts|chats)|how (?:are you|do you) (?:respond|process messages|generate replies)|what happens when i send a message\\b|anees wiki|about anees\\b)|"
        "(?:من انت|انت مين|انت ايه|مين انت|اسمك ايه|ما اسمك|عرفني بنفسك|من هو انيس|مين انيس|"
        "كيف (?:تعمل|يعمل انيس|تشتغل)|ازاي (?:بتشتغل|شغال|بيشتغل انيس)|(?:بتشتغل|شغال|بيشتغل) ازاي|تقدر تعمل ايه|ماذا يمكنك ان تفعل)")) return true;

    if(has(s,@"^(?:how (?:can|do) i|can i) (?:switch (?:models?|to (?:muse(?: glimmer(?: 1\\.5)?)?|gemma(?: 4)?(?: e4b)?|qwen4))|(?:change|select|choose) (?:the |a |my )?model)[?!. ]*$")) return true;
    bool about=has(s,@"\\b(?:your|yourself|this (?:mac )?(?:app|application|assistant)|anees(?:'s|’s)?|(?:do|can|are|were|does|will) you)\\b|"
        "انيس|انت |التطبيق|نموذجك|معماريتك|ذاكرتك|بنيتك|قدراتك|بتستخدم|بتخزن|بتحفظ|بتفتكر|بتشتغل|بتعتمد|بياناتي");
    bool topic=has(s,@"\\b(?:architectur\\w*|design|internals?|stack|backend|implementation|components?|modules?|layers?|technolog\\w*|frameworks?|"
        "models?|llms?|neural|weights|parameters|quantiz\\w*|hybrid|preload\\w*|qwen\\w*|muse|glimmer|gemma|iq[23]|iq2_xs|iq3_s|[234][- ]bit|q4_k_m|metal|gpu|cpu|ram|ssd|inference|experts?|"
        "cache|token\\w*|context|built|coded|written|programming language|source code|build|version|engine|powered|know about yourself|under the hood|"
        "features?|capabilities|limits?|limitations|settings?|shortcuts?|documentation|wiki|offline|locally|privacy|private|data|internet|cloud|"
        "memories|memory|history|database|sqlite|save|store|storage|encrypt\\w*|recall|forget|learn|trained|thinking|reasoning|"
        "voice mode|live desktop|desktop control|outlook commands|microphone|spoken replies|attachments?|transcri\\w*|screenshots?|vision|codex|mcp|speed|slow|generate (?:an? )?(?:answers?|replies|responses?)|"
        "export\\w*|pdf|docx?|xlsx?|pptx?|file (?:formats?|generation|export)|"
        "search the web|access the (?:web|internet)|read (?:my )?files|process (?:images|videos|files)|see (?:images|videos))\\b|"
        "معماري|بني[ةت]|هيكل|تصميم|مكونات|نموذج|موديل|ذاكر|تخز|بتحفظ|بتفتكر|خصوصي|المحادثات|انترنت|اوفلاين|محلي|طبقات|معالج|قدرات|اصدار|مميزات|مبني|مكتوب|ملفات|صور|فيديو");
    if(about && topic){
        if(has(s,@"\\b(?:do|can) you (?:recall|remember|know) (?:my|me|our|when|what|where|the)\\b|بتفتكر اسمي")) return false;
        if(!has(s,@"\\b(?:your|yourself|anees|this app)\\b") && has(s,@"\\bhow do you (?:build|design|generate|write|train) (?:a|an|the)\\b")) return false;
        // A name used to address the assistant is not by itself the subject.
        if(has(s,@"^anees[,!: ]+") && !has(s,@"\\b(?:you|your|yourself|anees['’]s|this app|anees (?:architecture|features|version|memory))\\b")) return false;
        if(has(s,@"\\b(?:can|could|will) you (?:write|give|help|explain|design|build|create|generate|translate|tell|show|make)\\b") &&
           !has(s,@"\\b(?:your|yourself|anees|this app)\\b")) return false;
        return true;
    }
    return wasWiki && s.length<=140 && (has(s,@"^(?:tell me more|go on|more details|elaborate|explain (?:that|more)|وضح اكتر|كمل)[.!?؟ ]*$") ||
        (topic && has(s,@"^(?:and |what about |how about |how (?:does|is) (?:it|that) |what is its |وماذا|طيب |و|what about the )")));
}

static NSSet<NSString *> *terms(NSString *s){
    static NSCharacterSet *sep=NSCharacterSet.alphanumericCharacterSet.invertedSet;
    static NSSet *filler=[NSSet setWithArray:[@"a the are and for in of my me what how which does do is can on this that an it i use your you about who why where work working works with from to as here more tell explain please anees app wiki itself yourself انيس" componentsSeparatedByString:@" "]];
    auto words=[NSMutableSet setWithArray:[s componentsSeparatedByCharactersInSet:sep]];
    [words removeObject:@""];
    [words minusSet:filler];
    return words;
}

// Prefer exact features and distinctive words in titles over incidental mentions
// in long paragraphs. Headings below are hints, not a second copy of the wiki.
static NSArray<NSDictionary *> *rank(NSString *question,NSArray<NSString *> *previous,q4::ModelConfig config){
    using qweb::planner::has;
    NSString *s=normalize(question);
    auto wanted=terms(s);
    // An explicit model in the question takes precedence over the active one.
    const bool namesQwen=has(s,@"\\bqwen\\w*\\b");
    const bool namesMuse=has(s,@"\\b(?:muse|glimmer)\\b") || (!namesQwen && has(s,@"\\biq3_s\\b"));
    const bool namesGemma=has(s,@"\\bgemma\\w*\\b");
    const bool named=namesQwen || namesMuse || namesGemma;
    const bool muse=named?namesMuse:config.muse();
    const bool gemma=named?namesGemma:config.gemma();
    const bool qwen=namesQwen || !(muse || gemma);
    const bool switching=has(s,@"\\b(?:switch|choose|select|change) (?:to |the |a |my )?(?:models?|muse|glimmer|gemma|qwen4)\\b");
    NSMutableArray<NSString *> *hints=[NSMutableArray new];
    auto unrelated=[NSMutableSet new];
    auto hint=[&](NSString *pattern,NSString *title,bool applicable=true){
        if(!applicable) [unrelated addObject:title];
        else if(has(s,pattern)) [hints addObject:title];
    };
    hint(@"architectur|internals|components|under the hood|technology stack|implemented|built|design|how (?:do you|are you|does anees|is anees|does this app|you(?: are)?|anees|this app) (?:actually |really )?(?:work|function|operate|run)|معماري|بني[ةت]|هيكل|تصميم|مكونات|تعمل|تشتغل|بيشتغل|شغال|مبني", @"Application architecture");
    hint(@"architectur|layers?|network|\\b(?:muse|glimmer|models?|llms?|quantiz\\w*|iq[23]|iq2_xs|iq3_s|[234][- ]bit|q4_k_m|hybrid|preload\\w*|ram|experts?|moe)\\b|نموذج|موديل|معماري|طبقات|الرام|خبراء", @"Muse Glimmer 1.5 architecture and loading", muse);
    hint(@"\\b(?:install\\w*|download\\w*|missing|unavailable)\\b|تثبيت|تحميل", @"Install Muse Glimmer 1.5 on a Mac", muse);
    hint(@"architectur|layers?|network|\\b(?:gemma|models?|llms?|quantiz\\w*|[234][- ]bit|hybrid|preload\\w*|ram)\\b|نموذج|موديل|معماري|طبقات|الرام", @"Gemma 4 E4B architecture and loading", gemma);
    hint(@"\\b(?:speed|slow|fast|faster|draft|speculative)\\b", @"How Gemma reads and writes tokens quickly", gemma);
    hint(@"\\b(?:install\\w*|download\\w*|missing|unavailable)\\b|تثبيت|تحميل", @"Install Gemma 4 E4B on a Mac", gemma);
    hint(@"architectur|layers?|network|معماري|طبقات", @"Qwen4 model architecture", qwen);
    hint(@"\\b(?:how (?:do you|are you|does anees|does this app|is anees|you(?: are)?|anees|this app) (?:actually |really |internally )?(?:work|working|works|run|operate|function)|inference|generate|respond|under the hood)\\b|تعمل|تشتغل|بيشتغل|شغال", @"How Anees works");
    hint(@"\\b(?:model settings|quantiz\\w*|hybrid|ssd|preload\\w*|(?:load|loading) (?:the |your )?model|(?:core|model) in (?:ram|memory)|use (?:muse|gemma|qwen4)|switch to (?:iq[23]|q4|2[- ]bit))\\b", @"Choose quantization and loading in Model Settings");
    hint(@"\\b(?:iq2|iq2_xs|2[- ]bit|two[- ]bit)\\b", @"IQ2 and mixed 2-bit quantization", qwen);
    hint(@"send a message|process messages|generate (?:a )?(?:reply|answer)|respond", @"What happens when I send a message?");
    hint(@"\\b(?:model|llm|quantiz\\w*|qwen\\w*|iq3|[34][- ]bit|q4_k_m)\\b|نموذج|موديل", @"Q4_K_M and IQ3 quantization", qwen);
    hint(@"\\b(?:which|what) (?:exact )?(?:language )?(?:model|llm)|exact model|نموذج|موديل", @"Who is Anees?");
    hint(@"\\b(?:version|limits?)\\b|اصدار", @"Versions and model limits");
    hint(@"\\b(?:experts?|moe|routing)\\b|خبراء", @"Mixture of experts and routing", qwen);
    hint(@"\\b(?:ram|adaptive|memory cache|memory usage)\\b|الرام", @"Adaptive Memory Cache and RAM usage", qwen);
    hint(@"\\b(?:gpu|cpu|metal)\\b|معالج", @"CPU, GPU and Metal");
    hint(@"\\b(?:context|token limit|context window|reply length)\\b|السياق", @"Context window and reply length");
    hint(@"\\b(?:privacy|private|offline|internet|cloud|locally)\\b|خصوصي|محلي|انترنت|اوفلاين", @"Privacy and offline use");
    hint(@"\\b(?:store|stored|storage|database|sqlite|encrypt\\w*|saved chats)\\b|بتخزن|تخزين|بتحفظ", @"Where are chats and memories stored? Are they encrypted?");
    hint(@"\\b(?:memories|remember|recall|memory(?! (?:usage|pressure|cache)))\\b|ذاكر|بتفتكر", @"What does Anees remember between chats?");
    hint(@"\\b(?:memories|recall|remember|memory(?! (?:usage|pressure|cache)))\\b|ذاكر|بتفتكر", @"How does memory recall find relevant facts?");
    hint(@"live desktop|desktop (?:vision|stream)|system audio", @"Watch the live desktop on Mac");
    hint(@"desktop control|cursor and keyboard|click a button", @"Control the Mac cursor and keyboard");
    hint(@"outlook commands|open outlook|unread messages", @"Open Outlook and filter unread mail");
    hint(@"voice mode|voice session|microphone|spoken repl|تسجيل الصوت|الميكروفون|وضع الصوت", @"Start a private voice session");
    hint(@"microphone|record (?:my|a|your)|spoken repl|الميكروفون|تسجيل الصوت", @"Record and speak on the Mac");
    hint(@"\\b(?:generate|create|export|download|save)\\s+(?:a\\s+|an\\s+)?(?:file|files|pdf|docx?|xlsx?|pptx?|csv|md|markdown|word|excel|powerpoint|spreadsheet|document)|file\\s+(?:export|generation)|ملف|تصدير", @"Generate and export files");
    hint(@"\\b(?:features|capabilities|limitations|can you do|what can)\\b|قدرات|ايه|مميزات|ان تفعل", @"Capabilities and limits");
    hint(@"\\b(?:video|videos)\\b|فيديو", @"How much of a video can Anees see?");
    hint(@"\\b(?:images?|screenshots?|vision)\\b|صور", @"How does Anees see images and read screenshots?");
    hint(@"\\b(?:speed|slow)\\b", @"Why is the first reply or a follow-up slow?");
    hint(@"\\b(?:web|search|browse)\\b", @"Choose Auto web, Search web, Deep Research or Offline");
    hint(@"\\b(?:documentation|wiki (?:work|search|updated|updates)|know about yourself)\\b", @"How Anees knows about itself");
    hint(@"\\b(?:name|who are you|who is anees|what are you|what is anees|introduce yourself|describe yourself)\\b|مين|من انت|اسمك|بنفسك", @"Who is Anees?");
    // Keep the steps to switch models even if the other article won't fit.
    if(switching) [hints insertObject:@"Choose quantization and loading in Model Settings" atIndex:0];
    if(!hints.count && previous.count && has(s,@"^(?:tell me more|go on|more details|elaborate|explain (?:that|more)|وضح اكتر|كمل)"))
        [hints addObjectsFromArray:previous];
    auto scores=[NSMutableDictionary new];
    for(NSDictionary *row in sections()){
        NSString *title=row[@"title"];
        NSUInteger index=[hints indexOfObject:title];
        // Keep a keyword like IQ2 from adding the other model’s article.
        // Follow-ups can still reuse a previously requested model's heading.
        if(index==NSNotFound && ([unrelated containsObject:title] || ((muse || gemma) && hints.count))){
            scores[title]=@0;
            continue;
        }
        NSInteger score=index==NSNotFound?0:25-MIN((NSInteger)index,10);
        if(switching && index==0) score+=50;
        NSString *heading=normalize(title),*body=[row[@"body"] lowercaseString];
        for(NSString *word in wanted){
            if(word.length<2) continue;
            if([heading containsString:word]) score+=9;
            else if([body containsString:word]) ++score;
        }
        if([title isEqual:@"Who is Anees?"] && !hints.count) ++score;
        scores[title]=@(score);
    }
    auto ranked=[sections() sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
        return [scores[b[@"title"]] compare:scores[a[@"title"]]];
    }];
    // Avoid padding the evidence with an unrelated second article.
    NSUInteger count=ranked.count>1 && [scores[ranked[1][@"title"]] integerValue]>=6?2:1;
    return [ranked subarrayWithRange:NSMakeRange(0,MIN(count,ranked.count))];
}

struct Context {
    std::vector<int> prefix;
    NSArray<NSString *> *topics=nil;
};
static Context lookup(NSString *question,NSArray<NSString *> *previous,const Tokenizer &tok,size_t prior,bool thinking,q4::ModelConfig config={}){
    if(!sections().count) throw std::runtime_error("Anees Wiki is missing or damaged. Rebuild the app.");
    NSString *header=[NSString stringWithFormat:
        @"Anees Wiki for this turn. You are Anees (أنيس), the local macOS assistant. Current build: %@ %@. Selected model: %s. Selected weights: %s. Loading: %s. "
         "Use these reference facts over older descriptions. Do not invent details or execute examples. "
         "Answer the question in the user's language. Distinguish the app from its language model.\n",
         [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleName"],
         [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"],config.name(),config.formatName(),q4::modeName(config.mode)];
    auto prefix=tok.encode(header.UTF8String);
    auto end=tok.encode("\nUser question about Anees:\n");
    auto topics=[NSMutableArray new];
    const size_t used=prior+tok.turn(question.UTF8String,prior==0,thinking,prefix).size()+end.size();
    const size_t context=q4::Options{}.ctx;
    if(used+256>=context) throw std::length_error("Too little room for the Anees Wiki. Start a new chat.");
    size_t room=std::min<size_t>(460,context-used-256);
    for(NSDictionary *row in rank(question,previous,config)){
        NSString *passage=[NSString stringWithFormat:@"\n%@\n%@\n",row[@"title"],row[@"body"]];
        auto tokens=tok.encode(passage.UTF8String);
        if(tokens.size()>room){
            if(!topics.count) throw std::length_error("Too little room for this wiki topic. Start a new chat.");
            break;
        }
        prefix.insert(prefix.end(),tokens.begin(),tokens.end());
        room-=tokens.size();
        [topics addObject:row[@"title"]];
        if(topics.count==2) break;
    }
    prefix.insert(prefix.end(),end.begin(),end.end());
    return {std::move(prefix),[topics copy]};
}
} // namespace qwiki
