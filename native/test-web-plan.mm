#include "web-plan.h"
#include <cstdio>
using namespace qweb;

int main() {
    @autoreleasepool {
        int checks=0;
        int failures=0;
        auto check=[&](bool ok, NSString *label, const Plan &p) {
            ++checks;
            if(!ok) {
                ++failures;
                fprintf(stderr,"Failed %s => query '%s', %zu URLs, error '%s'\n",
                    label.UTF8String,p.query.c_str(),p.urls.size(),p.error.c_str());
            }
        };
        auto topic=[&](NSString *message, const char *expected, Mode mode=Mode::Auto) {
            auto p=plan(message,mode);
            check(p.query==expected && p.error.empty() && p.urls.empty(),message,p);
        };
        auto off=[&](NSString *message, Mode mode=Mode::Auto) {
            auto p=plan(message,mode);
            check(p.query.empty() && p.urls.empty() && p.error.empty(),message,p);
        };
        auto blocked=[&](NSString *message) {
            off(message);
            for(Mode mode:{Mode::Deep,Mode::Search}) {
                auto p=plan(message,mode);
                check(p.query.empty() && p.urls.empty() && !p.error.empty(),message,p);
            }
        };
        topic(@"Please search the web for Qwen4-35B-A3B on Apple M4 Pro.", "Qwen4-35B-A3B Apple M4 Pro");
        NSString *software=@"gieve me mopre information about magnitude the open source tool which runs LLm models locally";
        for(Mode mode:{Mode::Auto,Mode::Search,Mode::Deep})
            topic(software,"magnitude open-source tool runs LLM models locally",mode);
        off(software,Mode::Offline);
        topic(@"Tell me more about Ollama, the open-source LLM tool.", "Ollama open-source LLM tool");
        topic(@"What is the open source editor Neovim?", "open-source editor Neovim");
        topic(@"Give me an overview of the GitHub project vLLM.", "GitHub project vLLM");
        topic(@"Please give me details on the npm package Zod.", "npm package Zod");
        topic(@"ما هي أداة Magnitude مفتوحة المصدر؟", "أداة Magnitude مفتوحة المصدر");
        off(@"Tell me more about it");
        off(@"Give me more information about Sam");
        off(@"Explain this open source project in the attached file");
        off(@"Write a story about an open source tool");
        off(@"Translate information about an open-source tool");
        off(@"What is the open source tool Ollama? Don't browse.");
        off(@"What is the GitHub project vLLM? Offline only.");
        for(Mode mode:{Mode::Auto,Mode::Search,Mode::Deep})
            off(@"Give me information about the open source app Ollama without searching",mode);
        blocked(@"Tell me about my private GitHub project");
        blocked(@"Give me information about the open source tool connected to /Users/test/demo");
        blocked(@"Tell me about an open source app with API key sk-example-secret");
        blocked(@"Tell me about the open source tool for user@example.com");
        topic(@"What is the current price of gold in Egypt?", "current price gold Egypt");
        topic(@"Who's the CEO of Apple?", "CEO Apple");
        topic(@"Cairo weather tomorrow", "Cairo weather tomorrow");
        topic(@"Look up photosynthesis and cite your sources.", "photosynthesis");
        topic(@"Latest version of macOS", "Latest version macOS");
        topic(@"What is the USD to EGP exchange rate?", "USD to EGP exchange rate");
        topic(@"ابحث على الإنترنت عن أحدث إصدارات بايثون", "أحدث إصدارات بايثون");
        topic(@"ما هو سعر الدولار في مصر اليوم؟", "سعر الدولار مصر اليوم");
        topic(@"ايه اخبار الطقس في القاهرة النهاردة؟", "اخبار الطقس القاهرة النهاردة");
        topic(@"دورلي على تاريخ الأهرامات", "تاريخ الأهرامات");
        topic(@"Photosynthesis", "Photosynthesis", Mode::Search);
        topic(@"History of libraries", "History libraries", Mode::Deep);
        for(NSString *s in @[@"Explain recursion", @"What's the capital of France?", @"Write a story about today's weather",
                            @"How does binary search work?", @"Explain current flow in a circuit", @"Translate latest news into Arabic",
                            @"ما هو التمثيل الضوئي؟", @"اكتب قصيدة عن الطقس اليوم", @"What is today's date?",
                            @"Reformat https://example.com as Markdown", @"What about it?", @"Look it up", @"What is the latest?",
                            @"Can you help me now?"])
            off(s);
        for(Mode mode:{Mode::Auto,Mode::Search,Mode::Deep,Mode::Offline})
            for(NSString *s in @[@"Don't search the web for the latest release", @"No web. Weather today?",
                                @"Offline only. Read https://example.com", @"Answer without browsing. Current exchange rate?",
                                @"Don't look this up. What's the latest news?", @"Latest release without using any external sources",
                                @"بدون بحث، ما هو الطقس اليوم؟", @"لا تبحث على الإنترنت عن آخر الأخبار", @"من غير ما تستخدم النت، سعر الدولار النهاردة"])
                off(s,mode);
        off(@"Read https://example.com",Mode::Offline);
        off(@"Search for news",Mode::Offline);
        for(NSString *s in @[@"Search my private account", @"Look up today's weather near me",
                            @"Search alice@example.com", @"Find the current value for /Users/demo/file", @"Search ~/Projects",
                            @"Search C:\\Temp\\public", @"Look up API key sk-example-secret", @"Search latest EIN 123456789",
                            @"Search token abc123", @"Search hf_abcdef", @"Search report.pdf", @"Latest deployment for host.lan",
                            @"Search +1 (202) 555-0188", @"Latest version:\nTraceback (most recent call last)", @"Search function(a) { return 2; }",
                            @"Search x = a + b", @"Check online for an attached invoice", @"ابحث عن رقم الهاتف ٠١٠١٢٣٤٥٦٧٨",
                            @"https://127.0.0.1/path", @"http://example.com", @"Read https://internal.lan",
                            @"https://example.com/?access_token=private", @"https://example.com/?%61pi_key=hidden",
                            @"https://example.com/?signature=z", @"https://example.com/?email=person%40test.net",
                            @"https://username:password@example.com/private", @"https://[::1]/", @"file:///Users/demo",
                            @"Read https://example.com and https://localhost", @"https://example.com/a?x=abc%0d%0a",
                            @"Read https://example.com/1 https://example.com/2 https://example.com/3 https://example.com/4 https://example.com/5",
                            [@"Search " stringByPaddingToLength:256 withString:@"words " startingAtIndex:0]])
            blocked(s);
        for(Mode mode:{Mode::Auto,Mode::Search,Mode::Deep}) {
            auto p=plan(@"Read (https://example.com/a?x=1&utm_source=demo#fragment) and https://example.org/b.",mode);
            check(p.query.empty() && p.error.empty() && p.urls==std::vector<std::string>{
                "https://example.com/a?x=1","https://example.org/b"},@"URL normalization",p);
        }
        auto duplicate=plan(@"لخص https://example.org/a#one و https://example.org/a#two",Mode::Auto);
        check(duplicate.query.empty() && duplicate.urls==std::vector<std::string>{"https://example.org/a"},
              @"Duplicate URL",duplicate);
        printf("Web planner: %d checks, %d failures\n",checks,failures);
        return failures?1:0;
    }
}
