// Offline parser tests. No model, window or database required.
#include "memory-request.h"
#include <cstdio>

int main() {
    @autoreleasepool {
        int checks=0,failures=0;
        auto expect=[&](NSString *message,NSString *expected) {
            NSString *fact=q4::memoryRequest(message);
            ++checks;
            if(fact==expected || [fact isEqualToString:expected]) return;
            ++failures;
            fprintf(stderr,"For '%s' expected '%s', got '%s'\n",message.UTF8String,
                    expected?expected.UTF8String:"<nil>",fact?fact.UTF8String:"<nil>");
        };
        expect(@"Remember that my name is Mira.",@"my name is Mira.");
        expect(@"Please remember: I like tea",@"I like tea");
        expect(@"Can you remember that I live in Cairo?",@"I live in Cairo");
        expect(@"I want you to remember my dog is Max",@"my dog is Max");
        expect(@"  rEMEMBer   this:  I prefer eBooks!  \n",@"I prefer eBooks!");
        expect(@"Remember this:\nI drink tea.\nNo sugar.",@"I drink tea.\nNo sugar.");
        expect(@"I’d like you to remember that my cat is Cleo.",@"my cat is Cleo.");
        expect(@"Remember this for later: Paint code #046.",@"Paint code #046.");
        expect(@"My dog is named Elmo, please remember that.",@"My dog is named Elmo");
        expect(@"My dog is named Elmo\nRemember this.",@"My dog is named Elmo");
        expect(@"Can you remember this?",@"");
        expect(@"Remember my last message",@"");
        expect(@"Save this to memory: https://example.org/Me?q=Tea&lang=en#top",
               @"https://example.org/Me?q=Tea&lang=en#top");
        expect(@"تذكر أن اسمي أحمد",@"اسمي أحمد");
        expect(@"افتكر إن لوني المفضل أزرق",@"لوني المفضل أزرق");
        expect(@"احفظ في ذاكرتك: أحب الشاي، بلا سكر.",@"أحب الشاي، بلا سكر.");

        for(NSString *message in @[@"Remember",@"Remember this",@"Please remember:  ",@"تذكر"])
            expect(message,@"");
        for(NSString *message in @[@"",@"My name is Mira.",@"Do you remember my name?",
                @"Remember when we met?",@"Can you remember what I said?",@"Remember to call me tomorrow",
                @"Can you remember my name?",@"Could you remember my birthday",
                @"Don't remember that my name is Mira.",@"Please do not remember this: tea",
                @"\"Remember that I like tea.\"",@"```\nRemember this: tea\n```",
                @"Translate: Remember this: tea",@"Remembering to buy tea",@"هل تتذكر اسمي؟",@"لا تحفظ اسمي"])
            expect(message,nil);
        if(failures) return 1;
        printf("Passed %d memory request checks.\n",checks);
    }
}
