#pragma once
#import <Foundation/Foundation.h>
#import <PDFKit/PDFKit.h>
#include <libxml/xmlreader.h>
#include <fcntl.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>
#include <algorithm>
#include <cstring>
#include <functional>
#include <memory>
#include <stdexcept>

// macOS ships libarchive and its linker stub but some SDKs omit the headers.
#if __has_include(<archive.h>) && __has_include(<archive_entry.h>)
#include <archive.h>
#include <archive_entry.h>
#else
extern "C" {
struct archive;
struct archive_entry;
archive *archive_read_new(void);
int archive_read_support_format_zip_seekable(archive *);
int archive_read_open_memory(archive *,const void *,size_t);
int archive_read_next_header(archive *,archive_entry **);
ssize_t archive_read_data(archive *,void *,size_t);
int archive_read_free(archive *);
const char *archive_entry_pathname(archive_entry *);
mode_t archive_entry_filetype(archive_entry *);
int64_t archive_entry_size(archive_entry *);
int archive_entry_is_encrypted(archive_entry *);
}
#endif

namespace qfiles {
static inline bool isDocument(NSString *ext) {
    static NSSet *supported=[NSSet setWithArray:[@"pdf docx pptx xlsx txt text md markdown mdx rst tex csv tsv "
        "log json jsonl ndjson xml html htm css scss svg yaml yml toml ini cfg conf sql srt vtt "
        "c h cc cpp cxx hpp m mm metal swift py rb js jsx ts tsx java kt kts cs go rs php sh bash zsh "
        "fish ps1 lua dart scala r jl vue svelte gradle cmake diff patch" componentsSeparatedByString:@" "]];
    return ext.length && [supported containsObject:ext.lowercaseString];
}

namespace docs {
using Cancel=std::function<bool()>;
constexpr size_t MiB=1024*1024, maxFile=32*MiB, maxText=80000;
static void check(const Cancel &cancel) {
    if(cancel && cancel()) throw std::runtime_error("Cancelled.");
}
static NSData *localData(NSURL *file,const Cancel &cancel) {
    if(!file.isFileURL || file.host.length || file.query || file.fragment || !file.path.isAbsolutePath ||
       [file.path.pathComponents containsObject:@".."] || !file.fileSystemRepresentation)
        throw std::runtime_error("Choose a local document.");
    // Inspect iCloud placeholders before opening them, which could start a download.
    struct stat st{};
    struct statfs fs{};
    const char *path=file.fileSystemRepresentation;
    if(lstat(path,&st) || !S_ISREG(st.st_mode) || (st.st_flags&SF_DATALESS) ||
       statfs(path,&fs) || !(fs.f_flags&MNT_LOCAL))
        throw std::runtime_error("Choose a downloaded local document.");
    struct Handle { int fd; ~Handle(){if(fd>=0) close(fd);} };
    Handle h{open(path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)};
    auto before=st;
    if(h.fd<0 || fstat(h.fd,&st) || st.st_dev!=before.st_dev || st.st_ino!=before.st_ino ||
       !S_ISREG(st.st_mode) || (st.st_flags&SF_DATALESS))
        throw std::runtime_error("The document changed or could not be opened.");
    if(st.st_size<=0) throw std::runtime_error("This document is empty.");
    if(st.st_size>int64_t(maxFile)) throw std::runtime_error("Choose a document up to 32 MiB.");
    NSMutableData *data=[NSMutableData dataWithLength:st.st_size];
    for(size_t off=0;off<data.length;) {
        check(cancel);
        ssize_t n=read(h.fd,(char *)data.mutableBytes+off,std::min<size_t>(data.length-off,256*1024));
        if(n<=0) throw std::runtime_error("The document could not be read.");
        off+=n;
    }
    return data;
}

struct Text {
    NSMutableString *value=[NSMutableString new];
    bool full() const {return value.length>=maxText;}
    void append(NSString *s) {
        if(!s.length || full()) return;
        size_t room=maxText-value.length;
        if(s.length>room) {
            if(room>1 && CFStringIsSurrogateHighCharacter([s characterAtIndex:room-2])) --room;
            [value appendString:[s substringToIndex:room-1]];
            [value appendString:@"…"];
        } else [value appendString:s];
    }
    void section(NSString *kind,NSUInteger number,NSString *body) {
        body=[body stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(!body.length) return;
        append([NSString stringWithFormat:@"\n[%@ %lu]\n",kind,(unsigned long)number]);
        append(body);
        append(@"\n");
    }
    NSString *result() const {
        NSString *s=[value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(!s.length) throw std::runtime_error("No readable text was found in this document.");
        return s;
    }
};

static NSString *plain(NSData *data) {
    const auto b=(const uint8_t *)data.bytes;
    bool utf16=data.length>=2 && ((b[0]==0xff && b[1]==0xfe) || (b[0]==0xfe && b[1]==0xff));
    NSString *s=[[NSString alloc] initWithData:data encoding:utf16?NSUTF16StringEncoding:NSUTF8StringEncoding];
    static NSCharacterSet *binary=[NSCharacterSet characterSetWithCharactersInString:
        @"\0\1\2\3\4\5\6\7\10\16\17\20\21\22\23\24\25\26\27\30\31\32\33\34\35\36\37"];
    if(!s || [s rangeOfCharacterFromSet:binary].location!=NSNotFound)
        throw std::runtime_error("Choose a UTF-8 or UTF-16 text document.");
    Text out;
    out.append(s);
    return out.result();
}

static NSString *pdf(NSData *data,const Cancel &cancel) {
    PDFDocument *doc=[[PDFDocument alloc] initWithData:data];
    if(!doc || doc.isLocked || !doc.allowsCopying)
        throw std::runtime_error("Choose a readable PDF that allows text extraction.");
    if(doc.pageCount>1000) throw std::runtime_error("Choose a PDF of at most 1,000 pages.");
    Text out;
    for(NSUInteger i=0;i<doc.pageCount && !out.full();i++) @autoreleasepool {
        check(cancel);
        out.section(@"Page",i+1,[doc pageAtIndex:i].string);
    }
    if(!out.value.length) throw std::runtime_error("No PDF text found. For scanned pages, attach a screenshot or use OCR first.");
    return out.result();
}

// Read only known XML parts into memory. Never extract paths, follow links,
// execute macros, resolve package relationships or evaluate spreadsheet formulas.
using Parts=NSDictionary<NSString *,NSData *>;
static Parts *parts(NSData *data,NSString *ext,const Cancel &cancel) {
    const char *bad="This Office file is invalid, encrypted or too large.";
    std::unique_ptr<archive,decltype(&archive_read_free)> a(archive_read_new(),archive_read_free);
    if(!a || archive_read_support_format_zip_seekable(a.get()) ||
       archive_read_open_memory(a.get(),data.bytes,data.length)) throw std::runtime_error(bad);
    NSString *pattern=[ext isEqual:@"docx"]?@"^word/document\\.xml$":[ext isEqual:@"pptx"]?
        @"^ppt/slides/slide[0-9]{1,6}\\.xml$":@"^xl/(?:sharedStrings|worksheets/sheet[0-9]{1,6})\\.xml$";
    auto pick=[NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nullptr];
    NSMutableDictionary *files=[NSMutableDictionary new];
    size_t remaining=32*MiB;
    for(size_t count=0;;++count) @autoreleasepool {
        check(cancel);
        archive_entry *entry=nullptr;
        int status=archive_read_next_header(a.get(),&entry);
        if(status==1) break; // ARCHIVE_EOF
        if(status || !entry || count>=4096) throw std::runtime_error(bad);
        const char *path=archive_entry_pathname(entry);
        if(!path || strlen(path)>256) continue;
        NSString *name=[NSString stringWithUTF8String:path];
        if(!name || ![pick firstMatchInString:name options:0 range:{0,name.length}]) continue;
        int64_t n=archive_entry_size(entry);
        if(!S_ISREG(archive_entry_filetype(entry)) || archive_entry_is_encrypted(entry) || files[name] ||
           n<=0 || n>int64_t(std::min<size_t>(16*MiB,remaining))) throw std::runtime_error(bad);
        remaining-=n;
        auto part=[NSMutableData dataWithLength:n];
        for(size_t pos=0;pos<part.length;) {
            check(cancel);
            ssize_t r=archive_read_data(a.get(),(char *)part.mutableBytes+pos,std::min<size_t>(part.length-pos,65536));
            if(r<=0) throw std::runtime_error(bad);
            pos+=r;
        }
        char extra;
        if(archive_read_data(a.get(),&extra,1)!=0) throw std::runtime_error(bad);
        files[name]=part;
    }
    return files;
}

// Stream UTF-8 OOXML with no DTD, entities, network or XInclude processing.
enum class Kind { Word, Slide, Shared, Sheet };
static NSString *xmlPart(NSData *data,Kind kind,NSMutableArray<NSString *> *shared,const Cancel &cancel) {
    const char *bad="This Office document has invalid or unsupported XML.";
    const char *bytes=(const char *)data.bytes;
    if(!bytes || memchr(bytes,0,data.length) || memmem(bytes,data.length,"<!DOCTYPE",9))
        throw std::runtime_error(bad);
    int flags=XML_PARSE_NONET|XML_PARSE_NOERROR|XML_PARSE_NOWARNING|XML_PARSE_COMPACT;
    std::unique_ptr<xmlTextReader,decltype(&xmlFreeTextReader)> reader(
        xmlReaderForMemory(bytes,int(data.length),nullptr,"UTF-8",flags),xmlFreeTextReader);
    auto r=reader.get();
    if(!r) throw std::runtime_error(bad);
    Text out,cell;
    NSString *type=nil,*address=nil;
    int textDepth=-1,status=0;
    for(unsigned i=0;!out.full() && (status=xmlTextReaderRead(r))==1;++i) @autoreleasepool {
        if(!(i%256)) check(cancel);
        int node=xmlTextReaderNodeType(r),depth=xmlTextReaderDepth(r);
        if(depth>96 || i>1500000 || node==XML_READER_TYPE_DOCUMENT_TYPE || node==XML_READER_TYPE_ENTITY_REFERENCE)
            throw std::runtime_error(bad);
        if(textDepth>=0 && (node==XML_READER_TYPE_TEXT || node==XML_READER_TYPE_CDATA ||
           node==XML_READER_TYPE_SIGNIFICANT_WHITESPACE || node==XML_READER_TYPE_WHITESPACE)) {
            const auto v=xmlTextReaderConstValue(r);
            if(v) ((kind==Kind::Sheet || kind==Kind::Shared)?cell:out).append([NSString stringWithUTF8String:(const char *)v]);
        }
        bool start=node==XML_READER_TYPE_ELEMENT;
        bool end=node==XML_READER_TYPE_END_ELEMENT || (start && xmlTextReaderIsEmptyElement(r));
        if(!start && !end) continue;
        auto tag=[&](const char *name){return xmlStrEqual(xmlTextReaderConstLocalName(r),BAD_CAST name);};
        auto attr=[&](const char *name)->NSString *{
            xmlChar *v=xmlTextReaderGetAttribute(r,BAD_CAST name);
            if(!v) return nil;
            NSString *s=[NSString stringWithUTF8String:(const char *)v];
            xmlFree(v);
            return s;
        };
        if(start && (tag("t") || (kind==Kind::Sheet && tag("v")))) textDepth=depth;
        if(end && textDepth==depth) textDepth=-1;
        if(kind==Kind::Shared) {
            if(start && tag("si")) cell=Text{};
            if(end && tag("si")) {
                if(shared.count>=100000) throw std::runtime_error("Too many distinct spreadsheet strings.");
                [shared addObject:cell.value];
            }
        } else if(kind==Kind::Sheet) {
            if(start && tag("c")) {cell=Text{}; type=attr("t"); address=attr("r");}
            if(end && tag("c") && cell.value.length) {
                NSString *v=cell.value;
                if([type isEqual:@"s"]) {
                    if(v.length>8 || [v rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location!=NSNotFound ||
                       (NSUInteger)v.integerValue>=shared.count) throw std::runtime_error(bad);
                    v=shared[v.integerValue];
                } else if([type isEqual:@"b"]) v=v.boolValue?@"TRUE":@"FALSE";
                if(address.length && address.length<=12) {out.append(address); out.append(@": ");}
                out.append(v);
                out.append(@"\t");
            }
            if(end && tag("row")) out.append(@"\n");
        } else if((end && tag("p")) || (start && (tag("br") || tag("cr")))) out.append(@"\n");
        else if(start && tag("tab")) out.append(@"\t");
    }
    if(status<0) throw std::runtime_error(bad);
    return out.value;
}

static NSString *office(NSData *data,NSString *ext,const Cancel &cancel) {
    Parts *files=parts(data,ext,cancel);
    if([ext isEqual:@"docx"]) {
        Text out;
        out.append(xmlPart(files[@"word/document.xml"],Kind::Word,nil,cancel));
        return out.result();
    }
    bool slides=[ext isEqual:@"pptx"];
    NSMutableArray *shared=[NSMutableArray new];
    NSString *strings=@"xl/sharedStrings.xml";
    if(files[strings]) xmlPart(files[strings],Kind::Shared,shared,cancel);
    auto names=[files.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a,NSString *b) {
        return [a compare:b options:NSNumericSearch];
    }];
    Text out;
    NSUInteger index=0;
    for(NSString *name in names) @autoreleasepool {
        if(out.full()) break;
        if([name isEqual:strings]) continue;
        NSString *body=xmlPart(files[name],slides?Kind::Slide:Kind::Sheet,shared,cancel);
        out.section(slides?@"Slide":@"Sheet",++index,body);
    }
    return out.result();
}
} // docs

static inline NSString *readDocument(NSURL *file,const std::function<bool()> &cancel) {
    @try {
        docs::check(cancel);
        NSString *ext=file.pathExtension.lowercaseString;
        if(!isDocument(ext)) throw std::runtime_error("Unsupported document type.");
        NSData *data=docs::localData(file,cancel);
        if([ext isEqual:@"pdf"]) return docs::pdf(data,cancel);
        if([ext isEqual:@"docx"] || [ext isEqual:@"pptx"] || [ext isEqual:@"xlsx"]) return docs::office(data,ext,cancel);
        return docs::plain(data);
    } @catch(NSException *) {
        throw std::runtime_error("This document could not be read.");
    }
}
} // qfiles
