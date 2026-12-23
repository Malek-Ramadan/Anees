// Run without arguments for offline checks. --live uses public test pages only.
#include "web-fetch.h"
#include <iostream>

using namespace qweb;
static void check(bool result,const char *message){
    if(!result) throw std::runtime_error(message);
}
template<class F> static void fails(F run,const char *expected){
    try {run();}
    catch(const std::runtime_error &e){
        auto msg=std::string(e.what());
        check(msg.find("https://")==std::string::npos && msg.find("secret")==std::string::npos,
              "Error disclosed a link.");
        if(msg.find(expected)==std::string::npos) throw std::runtime_error("Unexpected error category: "+msg);
        return;
    }
    throw std::runtime_error("Expected request failure.");
}

static void offline(){
    for(auto s:{"https://www.python.org/","HTTPS://Example.COM:443/a?q=x%20y#z",
                "https://example.org/a@b","https://8.8.8.8/","https://[2606:4700:4700::1111]:443/"})
        check(publicURL(s),"Rejected public URL.");
    for(auto s:{"","file:///tmp/no","http://example.org","https:/example.org","https:///example.org",
                "https://localhost","https://localhost.","https://sub.localhost","https://host.lan",
                "https://machine.local","https://router.home.arpa","https://host.internal",
                "https://@example.org","https://user:pass@example.org","https://example.org:444",
                "https://example.org:443:443/","https://example.org:","https://example.org\\@test",
                "https://example.org/a b","https://example.org/\r\n","https://example..org","https://-host.com",
                "https://%31%32%37.0.0.1","https://0x7f.0x0.0x0.0x1","https://127.1","https://2130706433",
                "https://0177.0.0.1","https://[fe80::1%25en0]","https://[::ffff:127.0.0.1]"})
        check(!publicURL(s),"Accepted unsafe URL.");
    check(!publicURL(std::string("https://example.org")+char(0)+"hidden"),"Accepted null byte.");
    check(!publicURL("https://example.org/"+std::string(8192,'a')),"Accepted oversized URL.");

    auto ipv4=[](const char *ip,int port){
        sockaddr_in addr{};
        addr.sin_family=AF_INET;
        addr.sin_port=htons(port);
        check(inet_pton(AF_INET,ip,&addr.sin_addr)==1,"Bad test IPv4.");
        return fetch_detail::allowedPeer(reinterpret_cast<sockaddr *>(&addr),sizeof(addr));
    };
    for(auto ip:{"0.0.0.0","10.1.2.3","100.64.0.1","100.127.255.255","127.0.0.1","169.254.169.254",
                 "172.16.0.1","172.31.255.255","192.0.0.1","192.0.2.1","192.88.99.1","192.168.1.1",
                 "198.18.0.1","198.19.0.2","198.51.100.1","203.0.113.1","224.0.0.1","255.255.255.255"}){
        check(!ipv4(ip,443),"Unsafe IPv4 socket candidate.");
        check(!publicURL(std::string("https://")+ip+"/"),"Unsafe IPv4 literal.");
    }
    check(ipv4("8.8.8.8",443) && !ipv4("8.8.8.8",80),"Incorrect IPv4 port handling.");
    for(auto ip:{"::","::1","::ffff:192.168.1.1","64:ff9b::1","fc00::1","fe80::1","ff02::1",
                 "2001::1","2001:db8::1","2002:7f00:1::","3fff::1"}){
        sockaddr_in6 addr{};
        addr.sin6_family=AF_INET6;
        addr.sin6_port=htons(443);
        check(inet_pton(AF_INET6,ip,&addr.sin6_addr)==1,"Bad test IPv6.");
        check(!fetch_detail::allowedPeer(reinterpret_cast<sockaddr *>(&addr),sizeof(addr)),"Unsafe IPv6 socket candidate.");
        check(!publicURL(std::string("https://[")+ip+"]/"),"Unsafe IPv6 literal.");
    }
    for(auto type:{"text/html; charset=UTF-8","Text/Plain","application/json","application/rss+xml"})
        check(!fetch_detail::mediaType(type).empty(),"Expected a text format.");
    for(auto type:{"image/png","text/javascript","application/octet-stream","application/pdf","text/html-fake"})
        check(fetch_detail::mediaType(type).empty(),"Unexpected media type.");
    std::function<bool()> cancel=[] {return false;};
    fetch_detail::Transfer t{cancel,5};
    char input[]="abcde";
    check(t.write(input,1,5,&t)==5 && t.body=="abcde","Exact size response failed.");
    check(t.write(input,1,1,&t)==0 && t.overflow && t.body=="abcde","Decoded limit exceeded.");
    fails([]{fetch("https://127.0.0.1/?secret",{});},"public HTTPS");
    fails([]{fetch("https://example.org/?secret",[]{return true;});},"cancelled");
    fails([]{fetch("https://example.org/?secret",{},1,0);},"limits");
    std::cout<<"Passed offline HTTPS URL, socket, media, size and cancellation checks.\n";
}
int main(int argc,char **argv) try {
    offline();
    if(argc==2 && std::string(argv[1])=="--live"){
        auto page=fetch("https://www.python.org/",{});
        check(page.status==200 && page.mime=="text/html" && publicURL(page.url) &&
              page.body.find("Python")!=std::string::npos,"Public HTML fetch failed.");
        fails([]{fetch("https://www.python.org/",{},32);},"large");
        std::cout<<"Passed live HTTPS HTML fetch and size rejection.\n";
    }
    return 0;
} catch(const std::exception &e){
    std::cerr<<e.what()<<"\n";
    return 1;
}
