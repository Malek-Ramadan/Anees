#pragma once

#include <arpa/inet.h>
#include <curl/curl.h>
#include <sys/socket.h>
#include <chrono>
#include <functional>
#include <memory>
#include <stdexcept>
#include <string>
#include <string_view>
#include <utility>

namespace qweb {
struct Page {
    std::string url, mime, body;
    long status=0;
};

namespace fetch_detail {
static inline std::string lower(std::string_view s){
    std::string out(s);
    for(char &c:out) if(c>='A' && c<='Z') c+=('a'-'A');
    return out;
}

// Exclude special-purpose, private, shared, link-local, documentation,
// multicast and reserved blocks. Apply the same policy to DNS answers.
static inline bool routable(const in_addr &a){
    const auto *p=reinterpret_cast<const unsigned char *>(&a.s_addr);
    if(p[0]==0 || p[0]==10 || p[0]==127 || p[0]>=224) return false;
    if(p[0]==100 && p[1]>=64 && p[1]<=127) return false;
    if(p[0]==169 && p[1]==254) return false;
    if(p[0]==172 && p[1]>=16 && p[1]<=31) return false;
    if(p[0]==192 && (p[1]==168 || (p[1]==0 && (p[2]==0 || p[2]==2)) ||
                     (p[1]==88 && p[2]==99))) return false;
    if(p[0]==198 && (p[1]==18 || p[1]==19 || (p[1]==51 && p[2]==100))) return false;
    if(p[0]==203 && p[1]==0 && p[2]==113) return false;
    return true;
}
static inline bool routable(const in6_addr &a){
    const auto *p=a.s6_addr;
    // Only global unicast. Also exclude special assignments, documentation
    // and 6to4, which can embed an otherwise forbidden IPv4 destination.
    return (p[0]&0xe0)==0x20 &&
           !(p[0]==0x20 && p[1]==1 && (p[2]<2 || (p[2]==0xd && p[3]==0xb8))) &&
           !(p[0]==0x20 && p[1]==2) &&
           !(p[0]==0x3f && p[1]==0xff && (p[2]&0xf0)==0);
}
static inline bool allowedPeer(const sockaddr *addr,unsigned len){
    if(!addr || len<sizeof(sockaddr)) return false;
    if(addr->sa_family==AF_INET && len>=sizeof(sockaddr_in)){
        auto p=reinterpret_cast<const sockaddr_in *>(addr);
        return ntohs(p->sin_port)==443 && routable(p->sin_addr);
    }
    if(addr->sa_family==AF_INET6 && len>=sizeof(sockaddr_in6)){
        auto p=reinterpret_cast<const sockaddr_in6 *>(addr);
        return !p->sin6_scope_id && ntohs(p->sin6_port)==443 && routable(p->sin6_addr);
    }
    return false;
}
// Check the actual candidate before connect(), including every fallback
// address. A separate preflight DNS lookup would allow DNS rebinding.
static inline curl_socket_t openSocket(void *,curlsocktype purpose,curl_sockaddr *peer){
    if(purpose!=CURLSOCKTYPE_IPCXN || !peer || peer->socktype!=SOCK_STREAM ||
       peer->family!=peer->addr.sa_family || !allowedPeer(&peer->addr,peer->addrlen))
        return CURL_SOCKET_BAD;
    return socket(peer->family,peer->socktype,peer->protocol);
}

static inline bool hostname(std::string host){
    if(host.empty() || host.size()>253) return false;
    in_addr v4{};
    if(inet_pton(AF_INET,host.c_str(),&v4)==1){
        char canonical[INET_ADDRSTRLEN];
        return inet_ntop(AF_INET,&v4,canonical,sizeof(canonical)) && host==canonical && routable(v4);
    }
    const auto dot=host.rfind('.');
    if(dot==std::string::npos || dot+2>=host.size()) return false;
    const auto tld=host.substr(dot+1);
    // Require a DNS suffix. This also excludes shortened and nondecimal IPv4.
    if(tld[0]<'a' || tld[0]>'z') return false;
    for(const char *suffix:{"local","localhost","localdomain","internal","lan","home","corp",
                            "intranet","arpa","onion","test","invalid","example","alt"})
        if(tld==suffix) return false;
    for(size_t i=0;i<host.size();){
        auto j=host.find('.',i);
        if(j==std::string::npos) j=host.size();
        if(j==i || j-i>63 || host[i]=='-' || host[j-1]=='-') return false;
        for(;i<j;++i) if(!(host[i]>='a' && host[i]<='z') &&
                        !(host[i]>='0' && host[i]<='9') && host[i]!='-') return false;
        ++i;
    }
    return true;
}

static inline std::string mediaType(const char *value){
    std::string_view s=value?value:"";
    s=s.substr(0,s.find(';'));
    while(!s.empty() && (s.back()==' ' || s.back()=='\t')) s.remove_suffix(1);
    while(!s.empty() && (s.front()==' ' || s.front()=='\t')) s.remove_prefix(1);
    const auto mime=lower(s);
    for(const char *m:{"text/html","text/plain","text/markdown","text/xml","text/csv",
                       "application/xhtml+xml","application/xml","application/rss+xml",
                       "application/atom+xml","application/json","application/feed+json",
                       "application/ld+json","application/rdf+xml"})
        if(mime==m) return mime;
    return {};
}

struct Transfer {
    const std::function<bool()> &cancel;
    size_t remaining, headers=96*1024;
    bool cancelled=false, overflow=false;
    std::string body{};

    bool stop() noexcept {
        try { if(cancel && cancel()) cancelled=true; }
        catch(...) { cancelled=true; }
        return cancelled;
    }
    static int progress(void *ctx,curl_off_t,curl_off_t,curl_off_t,curl_off_t){
        return static_cast<Transfer *>(ctx)->stop();
    }
    static size_t receive(void *ctx,const char *data,size_t size,size_t count,bool header) noexcept {
        auto &t=*static_cast<Transfer *>(ctx);
        if(t.stop() || !size) return 0;
        auto &left=header?t.headers:t.remaining;
        if(count>left/size){
            t.overflow=true;
            return 0;
        }
        const auto bytes=count*size;
        left-=bytes;
        if(!header){
            try { t.body.append(data,bytes); }
            catch(...) { return 0; }
        }
        return bytes;
    }
    static size_t write(char *p,size_t s,size_t n,void *ctx){return receive(ctx,p,s,n,false);}
    static size_t header(char *p,size_t s,size_t n,void *ctx){return receive(ctx,p,s,n,true);}
};
} // namespace fetch_detail

// Offline syntax check for link selection. A valid hostname still needs the
// socket-level check above whenever a connection is made.
static inline bool publicURL(const std::string &url){
    std::string_view s=url;
    if(s.size()>8192 || fetch_detail::lower(s.substr(0,8))!="https://") return false;
    for(unsigned char c:s) if(c<=32 || c==127 || c=='\\') return false;
    s.remove_prefix(8);
    auto authority=s.substr(0,s.find_first_of("/?#"));
    if(authority.size()>=4 && authority.substr(authority.size()-4)==":443") authority.remove_suffix(4);
    if(authority.size()>2 && authority.front()=='[' && authority.back()==']'){
        in6_addr ip{};
        auto host=std::string(authority.substr(1,authority.size()-2));
        return inet_pton(AF_INET6,host.c_str(),&ip)==1 && fetch_detail::routable(ip);
    }
    return fetch_detail::hostname(fetch_detail::lower(authority));
}

static inline Page fetch(const std::string &url,const std::function<bool()> &cancel,
                         size_t limit=1500000,long timeoutMs=9000){
    using namespace std::chrono;
    using std::runtime_error;
    const auto start=steady_clock::now();
    if(!limit || timeoutMs<=0) throw runtime_error("Invalid web request limits.");
    static const auto initialized=curl_global_init(CURL_GLOBAL_DEFAULT);
    if(initialized!=CURLE_OK) throw runtime_error("HTTPS is unavailable.");
    fetch_detail::Transfer t{cancel,limit};
    if(url.size()>8192) throw runtime_error("Only public HTTPS links are allowed.");
    std::string next=url;
    for(unsigned redirects=0;;++redirects){
        if(t.stop()) throw runtime_error("Web request cancelled.");
        if(!publicURL(next)) throw runtime_error("Only public HTTPS links are allowed.");
        next=next.substr(0,next.find('#'));
        const auto left=timeoutMs-duration_cast<milliseconds>(steady_clock::now()-start).count();
        if(left<=0) throw runtime_error("Web request timed out.");
        // A fresh handle per hop avoids inherited connections, cookies and
        // authentication. Do not forward the previous URL as a referrer.
        std::unique_ptr<CURL,decltype(&curl_easy_cleanup)> handle(curl_easy_init(),curl_easy_cleanup);
        auto *h=handle.get();
        if(!h) throw runtime_error("Cannot start HTTPS request.");
        auto set=[&](CURLoption option,auto value){
            if(curl_easy_setopt(h,option,value)!=CURLE_OK) throw runtime_error("Cannot configure HTTPS request.");
        };
        set(CURLOPT_URL,next.c_str());
        set(CURLOPT_PROTOCOLS_STR,"https");
        set(CURLOPT_DISALLOW_USERNAME_IN_URL,1L);
        set(CURLOPT_PROXY,"");
        set(CURLOPT_NETRC,long(CURL_NETRC_IGNORED));
        set(CURLOPT_HTTPAUTH,long(CURLAUTH_NONE));
        set(CURLOPT_FOLLOWLOCATION,0L);
        set(CURLOPT_SSL_VERIFYPEER,1L);
        set(CURLOPT_SSL_VERIFYHOST,2L);
        set(CURLOPT_OPENSOCKETFUNCTION,fetch_detail::openSocket);
        set(CURLOPT_NOSIGNAL,1L);
        set(CURLOPT_TIMEOUT_MS,long(left));
        set(CURLOPT_USERAGENT,"Anees/1.0 (macOS; user-initiated web search)");
        set(CURLOPT_ACCEPT_ENCODING,"");
        // Enforce the decoded limit in write(). A wire-size cutoff at the
        // same length can interrupt a compressed stream before it is decoded.
        set(CURLOPT_WRITEFUNCTION,fetch_detail::Transfer::write);
        set(CURLOPT_WRITEDATA,&t);
        set(CURLOPT_HEADERFUNCTION,fetch_detail::Transfer::header);
        set(CURLOPT_HEADERDATA,&t);
        set(CURLOPT_NOPROGRESS,0L);
        set(CURLOPT_XFERINFOFUNCTION,fetch_detail::Transfer::progress);
        set(CURLOPT_XFERINFODATA,&t);
        t.body.clear();
        auto result=curl_easy_perform(h);
        if(t.stop()) throw runtime_error("Web request cancelled.");
        if(result==CURLE_OPERATION_TIMEDOUT) throw runtime_error("Web request timed out.");
        if(t.overflow || result==CURLE_FILESIZE_EXCEEDED) throw runtime_error("Web response too large.");
        if(result!=CURLE_OK) throw runtime_error("HTTPS request failed ("+std::to_string(int(result))+").");
        long status=0;
        curl_easy_getinfo(h,CURLINFO_RESPONSE_CODE,&status);
        if(status==301 || status==302 || status==303 || status==307 || status==308){
            char *location=nullptr;
            curl_easy_getinfo(h,CURLINFO_REDIRECT_URL,&location);
            if(!location || redirects>=4) throw runtime_error("Invalid or excessive web redirects.");
            next=location;
            continue;
        }
        if(status<200 || status>=300) throw runtime_error("HTTP status "+std::to_string(status)+".");
        char *content=nullptr;
        curl_easy_getinfo(h,CURLINFO_CONTENT_TYPE,&content);
        auto mime=fetch_detail::mediaType(content);
        if(mime.empty()) throw runtime_error("Unsupported web content type.");
        for(unsigned char c:t.body) if((c<32 && c!='\r' && c!='\n' && c!='\t' && c!='\f') || c==127)
            throw runtime_error("Binary content is unsupported.");
        return {next,mime,std::move(t.body),status};
    }
}
} // namespace qweb
