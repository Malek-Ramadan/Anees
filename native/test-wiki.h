#pragma once
// No requests to the network, user preferences, user chat history or clipboard.
@implementation LocalChat (WikiChecks)
- (BOOL)checkWiki:(BOOL)live {
    using namespace qwiki;
    using qweb::Mode;
    auto require=[](bool ok,const char *why){if(!ok) throw std::runtime_error(why);};
    require(!historyDirectory && !rememberSelection && sections().count>30,"Isolated setup or bundled wiki missing");
    require([NSApp.helpMenu itemWithTitle:@"Anees Wiki"]!=nil && [[AneesWikiPanel new] checkReader],"Wiki menu or reader");
    tokenizer=std::make_unique<Tokenizer>(coreInfo.path,qwiki::identity(modelConfig));
    auto decode=[&](const std::vector<int> &tokens){
        std::string text;
        for(int id:tokens) text+=tokenizer->piece(id);
        return text;
    };
    require(decode(tokenizer->turn("Hi",true,false)).find("You are Anees")!=std::string::npos,"Missing system identity");
    require(decode(tokenizer->turn("Hi",false,true)).find("You are Anees")==std::string::npos,"System note repeated");
    for(NSArray *pair in @[
        @[@"Who are you?",@"Who is Anees?"],
        @[@"Does Anees have a voice mode?",@"Start a private voice session"],
        @[@"Does Anees support live desktop vision?",@"Watch the live desktop on Mac"],
        @[@"What are your Outlook commands?",@"Open Outlook and filter unread mail"],
        @[@"How do I use desktop control in Anees?",@"Control the Mac cursor and keyboard"],
        @[@"Anees, how do you work?",@"How Anees works"],
        @[@"Explain how you work under the hood.",@"Application architecture"],
        @[@"How are you working?",@"How Anees works"],
        @[@"What is your architecture?",@"Application architecture"],
        @[@"What is the architecture of it?",@"Qwen4 model architecture"],
        @[@"How do I change your quantization?",@"Choose quantization and loading in Model Settings"],
        @[@"How do I switch to Muse Glimmer 1.5?",@"Choose quantization and loading in Model Settings"],
        @[@"How can I install Muse Glimmer in Anees?",@"Install Muse Glimmer 1.5 on a Mac"],
        @[@"Does Anees support Muse Glimmer?",@"Muse Glimmer 1.5 architecture and loading"],
        @[@"How do I switch to Gemma 4 E4B?",@"Choose quantization and loading in Model Settings"],
        @[@"How can I install Gemma in Anees?",@"Install Gemma 4 E4B on a Mac"],
        @[@"Does Anees support Gemma 4?",@"Gemma 4 E4B architecture and loading"],
        @[@"Can Anees load the model in RAM?",@"Choose quantization and loading in Model Settings"],
        @[@"Does Anees support IQ2?",@"IQ2 and mixed 2-bit quantization"],
        @[@"Can you run a 2-bit model?",@"IQ2 and mixed 2-bit quantization"],
        @[@"Which model do you use?",@"Q4_K_M and IQ3 quantization"],
        @[@"Where do you store my chats?",@"Where are chats and memories stored? Are they encrypted?"],
        @[@"How does your memory work?",@"How does memory recall find relevant facts?"],
        @[@"يا أنيس، إزاي بتشتغل؟",@"How Anees works"],
        @[@"ما هي معماريتك؟",@"Qwen4 model architecture"],
        @[@"What version of Anees is this?",@"Versions and model limits"],
        @[@"Can Anees generate PDF files?",@"Generate and export files"],
        @[@"/wiki speculative decoding",@"Speculative decoding and the Q8 draft head"]
    ]){
        NSString *query=pair[0];
        input.string=query; [self previewWeb];
        require([webPreview.stringValue containsString:@"Anees Wiki"] && [webPreview.stringValue containsString:@"No web request"],
            query.UTF8String);
        auto found=lookup(query,nil,*tokenizer,0,false);
        NSLog(@"%@ → %@ (%zu tokens)",query,[found.topics componentsJoinedByString:@", "],found.prefix.size());
        require([found.topics containsObject:pair[1]] && decode(found.prefix).find(quantName(defaultQuant))!=std::string::npos &&
            found.prefix.size()<=600 && requested(query,Mode::Offline,false),"Wrong section, edition or wiki budget");
    }
    // Exercise the prompt metadata and article choice without requiring a Muse or Gemma download.
    for(ModelFamily family:{ModelFamily::Qwen,ModelFamily::Muse,ModelFamily::Gemma}){
        for(Quant q:{Quant::IQ2,Quant::IQ3,Quant::Q4}){
            ModelConfig config{q,LoadMode::Core,family};
            auto current=lookup(@"Which model do you use?",nil,*tokenizer,0,false,config);
            auto text=decode(current.prefix);
            require(text.find(string("Selected model: ")+config.name()+". Selected weights: "+config.formatName()+
                              ". Loading: Core in RAM.")!=string::npos,"Stale model setting in wiki context");
            require([current.topics containsObject:config.muse()?@"Muse Glimmer 1.5 architecture and loading":
                    config.gemma()?@"Gemma 4 E4B architecture and loading":
                    @"Q4_K_M and IQ3 quantization"],"Wrong model article");
        }
    }
    ModelConfig muse{Quant::IQ2,LoadMode::Full,ModelFamily::Muse};
    require(identity(muse).find("Muse Glimmer 1.5")!=string::npos && identity(muse).find("Qwen")==string::npos,
            "Incorrect Muse system identity");
    auto iq2=lookup(@"Does Anees support IQ2?",nil,*tokenizer,0,false,muse);
    require([iq2.topics containsObject:@"Muse Glimmer 1.5 architecture and loading"] &&
            ![iq2.topics containsObject:@"IQ2 and mixed 2-bit quantization"] &&
            ![iq2.topics containsObject:@"Preparing the IQ2 model"] &&
            decode(iq2.prefix).find("Selected weights: IQ2_XS. Loading: Full model in RAM.")!=string::npos,
            "Wrong Muse IQ2 settings");
    auto other=lookup(@"What is the Qwen4 architecture?",nil,*tokenizer,0,false,muse);
    require([other.topics containsObject:@"Qwen4 model architecture"] &&
            ![other.topics containsObject:@"Muse Glimmer 1.5 architecture and loading"],"Explicit model ignored");
    ModelConfig gemma{Quant::Q4,LoadMode::Core,ModelFamily::Gemma};
    require(identity(gemma).find("Gemma 4 E4B")!=string::npos && identity(gemma).find("Qwen")==string::npos,
            "Incorrect Gemma system identity");
    auto quick=lookup(@"Why are your models fast?",nil,*tokenizer,0,false,gemma);
    require([quick.topics containsObject:@"How Gemma reads and writes tokens quickly"] &&
            ![quick.topics containsObject:@"Q4_K_M and IQ3 quantization"],"Wrong Gemma speed article");
    auto rival=lookup(@"Does Anees support Muse Glimmer?",nil,*tokenizer,0,false,gemma);
    require([rival.topics containsObject:@"Muse Glimmer 1.5 architecture and loading"] &&
            ![rival.topics containsObject:@"Gemma 4 E4B architecture and loading"],"Explicit model ignored with Gemma");
    for(NSString *query in @[@"Who won the match today?",@"What is my favorite tea?",@"What is the capital of France?",
                            @"Anees, explain Roman architecture",@"Can you design a database?",@"Do you recall my favorite color?",@"Can you search the web for a GPU?",@"How do you work out a percentage?",@"How does a CPU work?",
                            @"What is the latest version of Python?",@"Search for Muse Glimmer benchmarks",@"Search for Gemma benchmarks",
                            @"Review https://example.com/",@"Explain neural network architecture."])
        require(!requested(query,Mode::Auto,true),query.UTF8String);
    require(requested(@"Tell me more",Mode::Offline,true) && !requested(@"Tell me more",Mode::Auto,false) &&
        requested(@"/wiki versions",Mode::Deep,false) && !requested(@"What is your architecture?",Mode::Search,false),
        "Follow-up or explicit routing");
    input.string=@"Remember that my favorite application is Anees";
    [self previewWeb];
    require([webPreview.stringValue containsString:@"Save to memory"],"Save command took wiki path");
    pendingFiles=@[[QwenAttachment new]];
    require(![self useWiki:@"How do you work?"],"Attachment took wiki path");
    pendingFiles=nil;
    bool rejected=false;
    try {lookup(@"How do you work?",nil,*tokenizer,32740,true);} catch(const std::length_error &){rejected=true;}
    require(rejected,"Wiki overflow");
    [transcript begin:@"Who are you?" thinking:NO];
    transcript.current.wiki=@[@"Who is Anees?"];
    [transcript push:@"I am Anees." endsThinking:NO]; [transcript finish:nil];
    auto rows=[transcript snapshotWithPendingNotice:nil];
    auto saved=qwen_history::payload(@{@"turns":rows,@"tokens":[NSData data],@"think":@NO,@"budget":@2048});
    [transcript restore:saved[@"turns"]];
    auto range=[chat.string rangeOfString:@"Who is Anees?"];
    require(range.location!=NSNotFound,"Lost local citation");
    auto handler=transcript.openTopic;
    __block NSString *opened=nil;
    transcript.openTopic=^(NSString *title){opened=title;};
    id link=[chat.textStorage attribute:NSLinkAttributeName atIndex:range.location effectiveRange:nil];
    [chat clickedOnLink:link atIndex:range.location];
    transcript.openTopic=handler;
    require([opened isEqual:@"Who is Anees?"] && [transcript.current.source isEqual:@"I am Anees."],"Local source link or copied answer");
    [self reset:nil];
    NSLog(@"Offline wiki, identity, routing, token limits and citation checks passed");
    if(!live) return YES;
    greedyForChecks=YES;
    [webMenu selectItemAtIndex:NSInteger(Mode::Offline)];
    for(NSString *query in @[@"Who are you? Give your name and the exact model in one short sentence.",
                            @"What is your architecture? In two sentences, name your macOS UI framework and GPU API."]){
        input.string=query;
        [self submit:nil];
        double deadline=now()+240;
        while(running && now()<deadline)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.03]];
        auto reply=transcript.current;
        NSLog(@"%@ — %@",status.stringValue,reply.body);
        require(!running && reply.wiki.count && !reply.sources && [reply.prompt isEqual:query] &&
                [status.stringValue containsString:@"Used Anees Wiki"] && committedTokens.length,"Live wiki routing");
        if([query hasPrefix:@"Who"])
            require([reply.body localizedCaseInsensitiveContainsString:@"Anees"] && [reply.body containsString:@"Qwen4"],"Incorrect assistant identity");
        else require([reply.body containsString:@"AppKit"] && [reply.body containsString:@"Metal"],"Incorrect Mac architecture");
    }
    return YES;
}
@end
