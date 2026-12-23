// Offline fixtures only. These tests never send a search to any provider.
#include "web-search.h"
#include <iostream>

using namespace qweb;
using namespace qweb::discovery;
static void check(bool ok,const char *message){
    if(!ok) throw std::runtime_error(message);
}
static void run(){
    check(encode("C++ #1 &?")=="C%2B%2B%20%231%20%26%3F","Query encoding");
    for(auto query:{"NASA news","News: releases","أخبار الفضاء","اخبار اليوم","آخر الأخبار"})
        check(primary(query).find("&df=w")!=std::string::npos,"Missing news filter");
    for(auto query:{"newspaper","latest release","weather today","تاريخ القاهرة","NASA&df=d","newest"})
        check(primary(query).find("&df=")==std::string::npos,"Unexpected date filter");
    Results r(2);
    r.html(R"(<div class="result result--ad"><a class="result__a" href="https://ad.com">Ad</a></div>
        <a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.org%2Fa%3Fx%3D1%26y%3D2&amp;rut=123">A &amp; B</a>
        <a class="result__snippet">A <b>space</b>   story.</a>
        <a class="result__a" href="https://EXAMPLE.org/a?x=1&amp;y=2#more">Duplicate</a>
        <a class="result__snippet">Wrong snippet</a>
        <a class="result__a" href="/l/?uddg=https%3A%2F%2F127.0.0.1%2F">Local</a>
        <a class="result__a" href="http://example.com/">Insecure</a>
        <a class="result-link" href="https://www.nasa.gov/">المريخ</a>
        <span class="result-snippet">Arabic &amp; English</span>
        <a class="result-link" href="https://example.net/">Beyond limit</a>)");
    check(r.hits.size()==2 && r.hits[0].title=="A & B" &&
          r.hits[0].url=="https://example.org/a?x=1&y=2" && r.hits[0].snippet=="A space story.",
          "DuckDuckGo URL, text or duplicate handling");
    check(r.hits[1].title=="المريخ" && r.hits[1].snippet=="Arabic & English","UTF-8 or Lite parser");
    Results news(3);
    news.html("<form action='/challenge'><a href='https://example.com'>Verify</a></form>");
    check(news.hits.empty(),"Non-result page accepted");
    news.news(R"(<h4 class="s-title fz-20"><a href="https://example.org/news">World</a></h4>
                 <span class="s-time">2 days ago</span><p class="s-desc fz-14">A <b>report</b>.</p>)");
    news.news(R"(<rss><channel><item><title>A &amp; B</title><link>https://example.com/story</link>
                 <description>New article.</description></item></channel></rss>)");
    check(news.hits.size()==2 && news.hits[0].snippet=="A report." &&
          news.hits[1].url=="https://example.com/story" && news.hits[1].title=="A & B","News parser");
    check(search("",4,{}).empty() && search("x",0,{}).empty(),"Empty search");
    bool stopped=false;
    try { (void)search("cancel",5,[]{return true;}); }
    catch(const std::runtime_error &e){ stopped=std::string(e.what()).find("cancel")!=std::string::npos; }
    check(stopped,"Cancellation failed");
}
int main(){
    @autoreleasepool {
        try {run();}
        catch(const std::exception &e){std::cerr<<e.what()<<'\n'; return 1;}
        std::cout<<"Web search encoding, filtering, result extraction and cancellation passed.\n";
    }
}
