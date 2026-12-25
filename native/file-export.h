#pragma once
#import <Cocoa/Cocoa.h>
#import <PDFKit/PDFKit.h>
#include "markdown.h"
#include "web-plan.h"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

#if __has_include(<archive.h>) && __has_include(<archive_entry.h>)
#include <archive.h>
#include <archive_entry.h>
#else
extern "C" {
struct archive;
struct archive_entry;
typedef int archive_open_callback(struct archive *, void *);
typedef ssize_t archive_write_callback(struct archive *, void *, const void *, size_t);
typedef int archive_close_callback(struct archive *, void *);
archive *archive_write_new(void);
int archive_write_set_format_zip(archive *);
int archive_write_set_bytes_per_block(archive *, int);
int archive_write_set_bytes_in_last_block(archive *, int);
int archive_write_open(archive *, void *, archive_open_callback *, archive_write_callback *, archive_close_callback *);
int archive_write_header(archive *, archive_entry *);
ssize_t archive_write_data(archive *, const void *, size_t);
int archive_write_close(archive *);
int archive_write_free(archive *);
archive_entry *archive_entry_new(void);
void archive_entry_set_pathname(archive_entry *, const char *);
void archive_entry_set_size(archive_entry *, int64_t);
void archive_entry_set_filetype(archive_entry *, unsigned int);
void archive_entry_set_perm(archive_entry *, mode_t);
void archive_entry_free(archive_entry *);
}
#endif

// Local multi-format document, spreadsheet and file generator.
// All conversion runs natively on this Mac without invoking Python or a shell.
@interface AneesGeneratedFile : NSObject
@property(nonatomic,copy) NSString *name;
@property(nonatomic,copy) NSString *ext;
@property(nonatomic,copy) NSString *content;
@property(nonatomic,copy) NSString *path;
@property(nonatomic) NSUInteger byteSize;
@property(nonatomic) BOOL expanded;
@property(nonatomic) BOOL inProgress;
@property(nonatomic) BOOL fromTag;
@end
@implementation AneesGeneratedFile
@end

namespace qexport {
constexpr NSUInteger maxFilesPerTurn=8;
constexpr NSUInteger maxContentChars=500000;

struct Request {
    NSArray<NSString *> *formats=nil; // lowercase extensions, e.g. @[@"pdf"]
    NSString *explicitName=nil;       // optional requested filename, e.g. @"report.pdf"
    bool active() const { return formats.count>0; }
};

struct ParsedReply {
    NSString *prose=@"";
    NSArray<AneesGeneratedFile *> *files=@[];
};

static inline NSString *formatSize(NSUInteger bytes) {
    if(bytes<1024) return [NSString stringWithFormat:@"%lu B",(unsigned long)bytes];
    if(bytes<1024*1024) return [NSString stringWithFormat:@"%.1f KB",bytes/1024.0];
    return [NSString stringWithFormat:@"%.2f MB",bytes/(1024.0*1024.0)];
}

static inline bool isSafeExtension(NSString *ext) {
    if(!ext.length || ext.length>12) return false;
    static NSRegularExpression *re=[NSRegularExpression regularExpressionWithPattern:@"^[a-z0-9][a-z0-9_-]{0,11}$" options:0 error:nil];
    return [re firstMatchInString:ext options:0 range:{0,ext.length}]!=nil;
}

static inline bool canOpenDirectly(NSString *ext) {
    static NSSet *blocked=[NSSet setWithArray:@[
        @"app",@"pkg",@"dmg",@"command",@"sh",@"bash",@"zsh",@"csh",@"fish",@"bat",@"cmd",@"ps1",
        @"workflow",@"action",@"scpt",@"scptd",@"applescript",@"terminal",@"inetloc",@"webloc",
        @"plist",@"exe",@"msi",@"jar",@"py",@"rb",@"pl",@"php",@"js",@"mjs",@"cjs",@"vbs"
    ]];
    NSString *e=ext.lowercaseString;
    return isSafeExtension(e) && ![blocked containsObject:e];
}

static inline NSString *sanitizeFilename(NSString *raw,NSString *fallbackExt=@"txt") {
    NSString *ext=isSafeExtension(fallbackExt.lowercaseString)?fallbackExt.lowercaseString:@"txt";
    NSString *base=[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]?:@"";
    // Take only the last path component if the model wrote a path.
    base=[base stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
    base=base.lastPathComponent?:@"";
    base=[base stringByReplacingOccurrencesOfString:@"[\\x00-\\x1f\\x7f:/\\\\*?\"<>|]+" withString:@"_"
                                            options:NSRegularExpressionSearch range:{0,base.length}];
    while([base hasPrefix:@"."]) base=[base substringFromIndex:1];
    base=[base stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" _."]];
    NSString *fileExt=base.pathExtension.lowercaseString;
    NSString *stem=fileExt.length?[base stringByDeletingPathExtension]:base;
    if(!isSafeExtension(fileExt)) fileExt=ext;
    stem=[stem stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" _."]];
    if(!stem.length) stem=@"Anees_Document";
    if(stem.length>88) stem=[stem substringToIndex:88];
    return [NSString stringWithFormat:@"%@.%@",stem,fileExt];
}

static inline NSString *deriveFilename(NSString *content,NSString *prompt,NSString *ext) {
    NSString *candidate=nil;
    // Prefer the first Markdown heading in the generated document.
    for(NSString *line in [content componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]){
        NSString *t=[line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if([t hasPrefix:@"#"]){
            t=[t stringByReplacingOccurrencesOfString:@"^#+\\s*" withString:@"" options:NSRegularExpressionSearch range:{0,t.length}];
            t=[t stringByReplacingOccurrencesOfString:@"[*_`~\\[\\]]+" withString:@"" options:NSRegularExpressionSearch range:{0,t.length}];
            t=[t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if(t.length>=3){ candidate=t; break; }
        }
    }
    if(!candidate.length && prompt.length){
        NSString *p=[prompt stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(p.length>64) p=[p substringToIndex:64];
        candidate=p;
    }
    if(!candidate.length) candidate=@"Anees_Document";
    candidate=[candidate stringByReplacingOccurrencesOfString:@"[^\\p{L}\\p{N}_ -]+" withString:@""
                                                      options:NSRegularExpressionSearch range:{0,candidate.length}];
    candidate=[candidate stringByReplacingOccurrencesOfString:@"\\s+" withString:@"_"
                                                      options:NSRegularExpressionSearch range:{0,candidate.length}];
    candidate=[candidate stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"_-"]];
    if(candidate.length>56) candidate=[candidate substringToIndex:56];
    return sanitizeFilename([candidate stringByAppendingFormat:@".%@",ext],ext);
}

static inline Request detectRequest(NSString *prompt) {
    Request req;
    if(!prompt.length || prompt.length>4096) return req;
    using qweb::planner::has;
    NSString *s=qweb::planner::fold([prompt stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]);
    s=[s stringByReplacingOccurrencesOfString:@"\\s+" withString:@" " options:NSRegularExpressionSearch range:{0,s.length}];
    if(!s.length) return req;
    // Ignore explicit wiki questions and pure code-script tutorials ("write a python script to generate a pdf").
    if(has(s,@"^/wiki(?: |$)")) return req;
    if(has(s,@"\\b(?:what (?:is|are) (?:a |an )?(?:pdf|docx?|xlsx?|pptx?|csv|markdown|rtf)|how (?:does|do) (?:pdf|docx?|xlsx?) work|"
        "which (?:documents?|files?|formats?) can (?:you|anees)|can (?:you|anees) (?:read|open|generate|create|export|make|save) (?:(?:a |an )?(?:pdf|docx?|xlsx?|pptx?|csv|markdown|md|word|excel|powerpoint|downloadable)(?:\\s+files?)?|files?)\\??$)"))
        return req;
    if(has(s,@"\\b(?:write|give|show|provide) (?:me )?(?:a |the )?(?:python|bash|shell|node|javascript|swift|c\\+\\+|ruby) (?:script|code|program)\\b") &&
       !has(s,@"\\.(?:py|sh|js|swift|cpp|rb)\\b"))
        return req;

    // Require an explicit generation / export / download / conversion intent.
    bool intent=has(s,@"\\b(?:generat\\w*|creat\\w*|mak\\w*|export\\w*|sav\\w*|convert\\w*|produc\\w*|build\\w*|prepar\\w*|compil\\w*|"
        "download\\w*|output\\w*|turn (?:this|it|that|the above) into|put (?:this|it|that|all of that) (?:in|into) (?:a |an )?|"
        "give me (?:this |it |that )?(?:as |in )?(?:a |an )?|send me (?:a |an )?|format (?:this|it|that) as|"
        "as (?:a |an )?(?:downloadable )?(?:pdf|docx?|xlsx?|pptx?|csv|tsv|md|markdown|html|rtf|txt|json|xml|yaml|file|word|excel|powerpoint|spreadsheet|document)|"
        "into (?:a |an )?(?:pdf|docx?|xlsx?|pptx?|csv|tsv|md|markdown|html|rtf|txt|json|xml|yaml|word|excel|powerpoint|spreadsheet|document))\\b|"
        "(?:اعمل(?:لي| لي|ي)?|انش[ئء]|جهز(?:لي| لي|ي)?|حول(?:ه|ها| ده| هذا)?|صدر(?:ه|ها)?|احفظ(?:ه|ها)?|ابعت(?:لي|هولي| لي)?|عايز|اريد|هات(?:لي| لي)?|استخرج|اصنع)\\s+(?:\\S+\\s+){0,3}(?:ل?ملف|ل?مستند|شيت|جدول|تقرير|عرض|كملف|بصيغ[هة]|لـ?|الى|على شكل|pdf|docx?|xlsx?|pptx?|csv|md|word|excel)");
    if(!intent) return req;

    NSMutableOrderedSet<NSString *> *found=[NSMutableOrderedSet new];
    // 1. Check explicit filename mentions like "report.pdf", "budget.xlsx", "hello.cpp".
    static NSRegularExpression *nameRe=[NSRegularExpression regularExpressionWithPattern:
        @"(?:^|[\\s\"'`(\\[])([\\p{L}\\p{N}_-]{1,64}\\.([a-z0-9]{1,10}))(?=$|[\\s\"'`.,!?;:)\\]])"
        options:NSRegularExpressionCaseInsensitive error:nil];
    for(NSTextCheckingResult *m in [nameRe matchesInString:prompt options:0 range:{0,prompt.length}]){
        NSString *full=[prompt substringWithRange:[m rangeAtIndex:1]];
        NSString *ext=[[prompt substringWithRange:[m rangeAtIndex:2]] lowercaseString];
        // Skip common non-file tokens like "e.g", "v1.5", "3.14", "c.++", "node.js" when clearly a product name.
        if([ext rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location==NSNotFound) continue;
        if([@[@"com",@"org",@"net",@"io",@"ai",@"gov",@"edu",@"co",@"app"] containsObject:ext]) continue;
        if(isSafeExtension(ext)){
            [found addObject:ext];
            if(!req.explicitName) req.explicitName=sanitizeFilename(full,ext);
        }
    }
    // 2. Check named formats in English and Arabic.
    auto checkFmt=[&](NSString *pattern,NSString *ext){
        if(has(s,pattern)) [found addObject:ext];
    };
    checkFmt(@"\\bpdf\\b|بي دي اف",@"pdf");
    checkFmt(@"\\bdocx\\b",@"docx");
    checkFmt(@"\\bdoc\\b(?!\\s*(?:string|comment|type))",@"doc");
    checkFmt(@"\\bword(?:\\s+(?:doc(?:ument)?|file))?\\b|ملف وورد|مستند وورد|\\bوورد\\b",@"docx");
    checkFmt(@"\\bxlsx\\b",@"xlsx");
    checkFmt(@"\\bxls\\b",@"xls");
    checkFmt(@"\\b(?:excel|spreadsheet|workbook)\\b|اكسيل|اكسل|شيت",@"xlsx");
    checkFmt(@"\\bpptx\\b|\\bpowerpoint\\b|باوربوينت|عرض تقديمي",@"pptx");
    checkFmt(@"\\b(?:markdown|md)\\b|ماركداون",@"md");
    checkFmt(@"\\bcsv\\b",@"csv");
    checkFmt(@"\\btsv\\b",@"tsv");
    checkFmt(@"\\bhtml?\\b",@"html");
    checkFmt(@"\\brtf\\b|rich text",@"rtf");
    checkFmt(@"\\bjson\\b",@"json");
    checkFmt(@"\\bxml\\b",@"xml");
    checkFmt(@"\\bya?ml\\b",@"yaml");
    checkFmt(@"\\bsvg\\b",@"svg");
    checkFmt(@"\\b(?:txt|plain ?text file|text file)\\b|ملف نصي",@"txt");

    // Avoid defaulting both docx and doc if the user explicitly wrote only ".doc",
    // or both xlsx and xls if the user wrote "Excel (.xls)".
    if([found containsObject:@"doc"] && !has(s,@"\\bdocx\\b") && !has(s,@"\\bword\\b|وورد"))
        [found removeObject:@"docx"];
    if([found containsObject:@"xls"] && !has(s,@"\\bxlsx\\b") && has(s,@"\\bxls\\b") &&
       !has(s,@"\\bxls\\s*(?:and|or|/|,)\\s*xlsx\\b"))
        [found removeObject:@"xlsx"];

    if(found.count){
        NSMutableArray *list=[NSMutableArray new];
        for(NSString *e in found){
            [list addObject:e];
            if(list.count>=4) break;
        }
        req.formats=[list copy];
    }
    return req;
}

static inline NSString *previewLabel(const Request &req) {
    if(!req.active()) return @"";
    NSMutableArray *upper=[NSMutableArray arrayWithCapacity:req.formats.count];
    for(NSString *e in req.formats) [upper addObject:e.uppercaseString];
    NSString *list=[upper componentsJoinedByString:@", "];
    return [NSString stringWithFormat:@"Generate %@ on send  ·  %@",
            req.formats.count>1?@"files":@"file", list];
}

static inline std::string promptInstruction(const Request &req) {
    if(!req.active()) return {};
    NSMutableArray *upper=[NSMutableArray arrayWithCapacity:req.formats.count];
    bool hasSheet=false;
    for(NSString *e in req.formats){
        [upper addObject:e.uppercaseString];
        if([@[@"xlsx",@"xls",@"csv",@"tsv"] containsObject:e]) hasSheet=true;
    }
    NSMutableString *s=[NSMutableString stringWithFormat:
        @"Anees File Generator is active for this turn (requested format: %@). "
         "Anees natively creates the real downloadable file on this Mac—NEVER say you cannot create files and NEVER give a Python script or print-to-PDF workaround unless the user explicitly asked for code. "
         "Wrap each file's complete content inside:\n"
         "<anees-file name=\"Descriptive_Name.%@\">\n"
         "...full file content...\n"
         "</anees-file>\n",
         [upper componentsJoinedByString:@", "], req.formats.firstObject];
    if(req.explicitName.length)
        [s appendFormat:@"Use the requested filename \"%@\" when appropriate. ",req.explicitName];
    if(hasSheet)
        [s appendString:@"For spreadsheets (.xlsx, .xls, .csv, .tsv), write clean Markdown tables (use ## Sheet Name headings for multiple sheets; formulas like =SUM(B2:B5) are supported in .xlsx) or CSV rows inside the tag. "];
    [s appendString:@"For documents (.pdf, .docx, .doc, .pptx, .rtf, .html, .md), write clean, well-structured Markdown inside the tag (for .pptx, separate slides with ## headings or ---). "
                     "For code or data formats (.json, .xml, .py, .cpp, etc.), write the exact raw file text inside the tag. "
                     "Keep text outside the tag to a brief confirmation.\n\nUser request:\n"];
    return s.UTF8String;
}

// Parse <anees-file name="...">...</anees-file> tags (complete or currently streaming).
static inline ParsedReply parseReply(NSString *body,BOOL streaming=NO) {
    ParsedReply out;
    if(!body.length) return out;
    static NSRegularExpression *openRe=[NSRegularExpression regularExpressionWithPattern:
        @"<anees-file\\s+(?:name|filename|file|path)\\s*=\\s*(?:\"([^\"\\r\\n]{1,180})\"|'([^'\\r\\n]{1,180})'|([^\\s>\"']{1,180}))\\s*>"
        options:NSRegularExpressionCaseInsensitive error:nil];
    NSString *closeTag=@"</anees-file>";
    NSMutableString *prose=[NSMutableString new];
    NSMutableArray<AneesGeneratedFile *> *files=[NSMutableArray new];
    NSUInteger cursor=0;
    while(cursor<body.length && files.count<maxFilesPerTurn){
        NSTextCheckingResult *m=[openRe firstMatchInString:body options:0 range:NSMakeRange(cursor,body.length-cursor)];
        if(!m){
            [prose appendString:[body substringFromIndex:cursor]];
            break;
        }
        [prose appendString:[body substringWithRange:NSMakeRange(cursor,m.range.location-cursor)]];
        NSString *rawName=nil;
        for(NSUInteger g=1;g<=3;++g){
            NSRange gr=[m rangeAtIndex:g];
            if(gr.location!=NSNotFound){ rawName=[body substringWithRange:gr]; break; }
        }
        NSUInteger contentStart=NSMaxRange(m.range);
        NSRange closeRange=[body rangeOfString:closeTag options:NSCaseInsensitiveSearch
                                         range:NSMakeRange(contentStart,body.length-contentStart)];
        BOOL complete=closeRange.location!=NSNotFound;
        NSUInteger contentEnd=complete?closeRange.location:body.length;
        NSString *content=[body substringWithRange:NSMakeRange(contentStart,contentEnd-contentStart)];
        if([content hasPrefix:@"\r\n"]) content=[content substringFromIndex:2];
        else if([content hasPrefix:@"\n"]) content=[content substringFromIndex:1];
        if([content hasSuffix:@"\r\n"]) content=[content substringToIndex:content.length-2];
        else if([content hasSuffix:@"\n"]) content=[content substringToIndex:content.length-1];
        if(content.length>maxContentChars) content=[content substringToIndex:maxContentChars];

        AneesGeneratedFile *f=[AneesGeneratedFile new];
        f.name=sanitizeFilename(rawName,@"txt");
        f.ext=f.name.pathExtension.lowercaseString;
        f.content=content;
        f.inProgress=!complete && streaming;
        f.fromTag=YES;
        [files addObject:f];
        if(!complete) break;
        cursor=NSMaxRange(closeRange);
    }
    // Trim extra blank lines left where tags were removed.
    NSString *cleanProse=[prose stringByReplacingOccurrencesOfString:@"\n{3,}" withString:@"\n\n"
                                                             options:NSRegularExpressionSearch range:{0,prose.length}];
    out.prose=[cleanProse stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    out.files=[files copy];
    return out;
}

static inline NSString *cleanSourceForCopy(NSString *body) {
    auto parsed=parseReply(body,NO);
    if(!parsed.files.count) return body?:@"";
    NSMutableString *res=[NSMutableString new];
    if(parsed.prose.length) [res appendString:parsed.prose];
    for(AneesGeneratedFile *f in parsed.files){
        if(!f.content.length) continue;
        if(res.length) [res appendString:@"\n\n"];
        [res appendString:f.content];
    }
    return res;
}

// ---------- Low-level XML, ZIP, Markdown, Table, Office, PDF Builders ----------

namespace detail {
static inline NSString *xmlEscape(NSString *s) {
    if(!s.length) return @"";
    NSMutableString *out=[NSMutableString stringWithCapacity:s.length+16];
    const NSUInteger n=s.length;
    for(NSUInteger i=0;i<n;++i){
        unichar c=[s characterAtIndex:i];
        if(c=='&') [out appendString:@"&amp;"];
        else if(c=='<') [out appendString:@"&lt;"];
        else if(c=='>') [out appendString:@"&gt;"];
        else if(c=='"') [out appendString:@"&quot;"];
        else if(c=='\'') [out appendString:@"&apos;"];
        else if(c==0x09 || c==0x0A || c==0x0D || (c>=0x20 && c!=0xFFFE && c!=0xFFFF))
            [out appendFormat:@"%C",c];
    }
    return out;
}

static inline NSString *htmlEscape(NSString *s) {
    return xmlEscape(s);
}

static inline bool hasRTL(NSString *s) {
    for(NSUInteger i=0;i<s.length;++i){
        unichar c=[s characterAtIndex:i];
        if((c>=0x0590 && c<=0x08FF) || (c>=0xFB50 && c<=0xFDFF) || (c>=0xFE70 && c<=0xFEFF)) return true;
        if((c>='A' && c<='Z') || (c>='a' && c<='z')) return false;
    }
    return false;
}

struct ZipEntry {
    std::string path;
    NSData *data;
};

static inline int zipOpenCb(archive *,void *) { return 0; }
static inline ssize_t zipWriteCb(archive *,void *client,const void *buf,size_t len) {
    NSMutableData *out=(__bridge NSMutableData *)client;
    [out appendBytes:buf length:len];
    return ssize_t(len);
}
static inline int zipCloseCb(archive *,void *) { return 0; }

static inline NSData *buildZip(const std::vector<ZipEntry> &entries) {
    NSMutableData *out=[NSMutableData new];
    std::unique_ptr<archive,decltype(&archive_write_free)> a(archive_write_new(),archive_write_free);
    if(!a) throw std::runtime_error("Could not initialize archive writer.");
    if(archive_write_set_format_zip(a.get()) ||
       archive_write_set_bytes_per_block(a.get(),0) ||
       archive_write_set_bytes_in_last_block(a.get(),1) ||
       archive_write_open(a.get(),(__bridge void *)out,zipOpenCb,zipWriteCb,zipCloseCb))
        throw std::runtime_error("Could not open ZIP stream.");
    for(const auto &e : entries){
        std::unique_ptr<archive_entry,decltype(&archive_entry_free)> entry(archive_entry_new(),archive_entry_free);
        if(!entry) throw std::runtime_error("Could not allocate ZIP entry.");
        archive_entry_set_pathname(entry.get(),e.path.c_str());
        archive_entry_set_size(entry.get(),int64_t(e.data.length));
        archive_entry_set_filetype(entry.get(),0100000); // AE_IFREG
        archive_entry_set_perm(entry.get(),0644);
        if(archive_write_header(a.get(),entry.get()))
            throw std::runtime_error("Failed writing ZIP header.");
        if(e.data.length){
            ssize_t written=archive_write_data(a.get(),e.data.bytes,e.data.length);
            if(written<0 || size_t(written)!=e.data.length)
                throw std::runtime_error("Failed writing ZIP payload.");
        }
    }
    if(archive_write_close(a.get())) throw std::runtime_error("Failed finalizing ZIP archive.");
    return out;
}

static inline NSData *utf8(NSString *s) {
    return [s dataUsingEncoding:NSUTF8StringEncoding]?:[NSData data];
}

// ---------- Print-ready NSAttributedString Renderer (for PDF, DOC, RTF) ----------

static inline NSAttributedString *renderPrintAttributed(NSString *source) {
    NSColor *ink=[NSColor colorWithSRGBRed:.11 green:.13 blue:.16 alpha:1];
    NSColor *headingInk=[NSColor colorWithSRGBRed:.06 green:.22 blue:.42 alpha:1];
    NSColor *codeInk=[NSColor colorWithSRGBRed:.16 green:.20 blue:.26 alpha:1];
    NSColor *inlineCodeBg=[NSColor colorWithSRGBRed:.93 green:.95 blue:.97 alpha:1];
    NSColor *codePanelBg=[NSColor colorWithSRGBRed:.95 green:.96 blue:.975 alpha:1];
    NSColor *quoteBg=[NSColor colorWithSRGBRed:.94 green:.965 blue:.995 alpha:1];
    NSColor *accent=[NSColor colorWithSRGBRed:.14 green:.40 blue:.76 alpha:1];
    NSColor *headerFill=[NSColor colorWithSRGBRed:.90 green:.94 blue:.985 alpha:1];
    NSColor *zebraFill=[NSColor colorWithSRGBRed:.975 green:.98 blue:.99 alpha:1];
    NSColor *borderInk=[NSColor colorWithSRGBRed:.80 green:.83 blue:.87 alpha:1];
    NSColor *mutedInk=[NSColor colorWithSRGBRed:.45 green:.49 blue:.54 alpha:1];

    auto para=[](CGFloat before,CGFloat after){
        NSMutableParagraphStyle *p=[NSMutableParagraphStyle new];
        p.baseWritingDirection=NSWritingDirectionNatural;
        p.lineSpacing=3.0;
        p.paragraphSpacingBefore=before;
        p.paragraphSpacing=after;
        return p;
    };
    auto mkText=[](NSString *s,NSFont *f,NSColor *c,NSParagraphStyle *p){
        return [[NSAttributedString alloc] initWithString:s attributes:@{
            NSFontAttributeName:f,NSForegroundColorAttributeName:c,NSParagraphStyleAttributeName:p}];
    };
    auto mkTable=[](NSInteger cols){
        NSTextTable *t=[NSTextTable new];
        t.numberOfColumns=cols;
        t.collapsesBorders=YES;
        [t setWidth:8 type:NSTextBlockValueTypeAbsolute forLayer:NSTextBlockLayerMargin edge:NSMaxYEdge];
        [t setContentWidth:100 type:NSTextBlockValueTypePercentage];
        return t;
    };
    auto mkCell=[](NSTextTable *t,NSInteger row,NSInteger col,NSColor *fill,CGFloat pad){
        NSTextTableBlock *b=[[NSTextTableBlock alloc] initWithTable:t startingRow:row rowSpan:1 startingColumn:col columnSpan:1];
        b.backgroundColor=fill;
        [b setWidth:pad type:NSTextBlockValueTypeAbsolute forLayer:NSTextBlockLayerPadding];
        return b;
    };

    if(!source.length) return [NSAttributedString new];
    auto doc=[[NSAttributedString alloc] initWithMarkdownString:source options:nil baseURL:nil error:nil];
    if(!doc.length)
        return mkText([source stringByAppendingString:@"\n"],[NSFont systemFontOfSize:11],ink,para(0,7));

    NSMutableAttributedString *out=[NSMutableAttributedString new];
    auto appendInlines=[&](NSRange range,NSMutableParagraphStyle *p,CGFloat size,bool bold,NSColor *baseInk){
        [doc enumerateAttributesInRange:range options:0 usingBlock:^(NSDictionary *a,NSRange r,BOOL *){
            NSUInteger flags=[a[NSInlinePresentationIntentAttributeName] unsignedIntegerValue];
            bool strong=bold || (flags&NSInlinePresentationIntentStronglyEmphasized);
            bool code=flags&NSInlinePresentationIntentCode;
            auto weight=strong?NSFontWeightSemibold:NSFontWeightRegular;
            NSFont *font=code?[NSFont monospacedSystemFontOfSize:size*.88 weight:weight]:
                              [NSFont systemFontOfSize:size weight:weight];
            if(flags&NSInlinePresentationIntentEmphasized)
                font=[NSFontManager.sharedFontManager convertFont:font toHaveTrait:NSItalicFontMask];
            NSMutableDictionary *attrs=[@{NSFontAttributeName:font,NSForegroundColorAttributeName:baseInk,
                                          NSParagraphStyleAttributeName:p} mutableCopy];
            if(code){
                attrs[NSBackgroundColorAttributeName]=inlineCodeBg;
                attrs[NSForegroundColorAttributeName]=codeInk;
            }
            if(flags&NSInlinePresentationIntentStrikethrough) attrs[NSStrikethroughStyleAttributeName]=@1;
            NSURL *link=a[NSLinkAttributeName];
            if([link isKindOfClass:NSURL.class] && link.host.length &&
               ([link.scheme.lowercaseString isEqual:@"https"] || [link.scheme.lowercaseString isEqual:@"http"])){
                attrs[NSLinkAttributeName]=link;
                attrs[NSForegroundColorAttributeName]=accent;
                attrs[NSUnderlineStyleAttributeName]=@(NSUnderlineStyleSingle);
            }
            NSString *val=[doc.string substringWithRange:r];
            if(flags&NSInlinePresentationIntentSoftBreak) val=@"\u2028";
            [out appendAttributedString:[[NSAttributedString alloc] initWithString:val attributes:attrs]];
        }];
    };

    NSTextTable *gridView=nil;
    NSPresentationIntent *gridIntent=nil;
    NSInteger gridIndex=0;
    auto writeCell=[&](NSRange r){
        NSInteger col=gridIndex%gridView.numberOfColumns, row=gridIndex/gridView.numberOfColumns;
        NSColor *fill=row==0?headerFill:(row%2?NSColor.whiteColor:zebraFill);
        NSTextTableBlock *b=mkCell(gridView,row,col,fill,5.5);
        [b setWidth:.6 type:NSTextBlockValueTypeAbsolute forLayer:NSTextBlockLayerBorder];
        [b setBorderColor:borderInk];
        auto p=para(0,0);
        p.textBlocks=@[b];
        auto align=gridIntent.columnAlignments[col].integerValue;
        if(align==NSPresentationIntentTableColumnAlignmentRight) p.alignment=NSTextAlignmentRight;
        if(align==NSPresentationIntentTableColumnAlignmentCenter) p.alignment=NSTextAlignmentCenter;
        if(r.length) appendInlines(r,p,9.8,row==0,row==0?headingInk:ink);
        [out appendAttributedString:mkText(@"\n",[NSFont systemFontOfSize:9.8],ink,p)];
        ++gridIndex;
    };
    auto finishGrid=[&](){
        if(!gridView) return;
        while(gridIndex%gridView.numberOfColumns) writeCell({0,0});
        gridView=nil; gridIntent=nil; gridIndex=0;
    };

    auto seenItems=[NSMutableIndexSet indexSet];
    NSRange r={0,0};
    for(NSUInteger start=0;start<doc.length;start=NSMaxRange(r)){
        NSPresentationIntent *block=[doc attribute:NSPresentationIntentAttributeName atIndex:start
                               longestEffectiveRange:&r inRange:NSMakeRange(start,doc.length-start)];
        auto kind=block.intentKind;
        if(kind==NSPresentationIntentKindTableCell){
            auto row=block.parentIntent;
            auto owner=row.parentIntent;
            if(!gridView || gridIntent.identity!=owner.identity){
                finishGrid();
                gridIntent=owner;
                gridView=mkTable(owner.columnCount);
            }
            while(gridIndex<row.row*gridView.numberOfColumns+block.column) writeCell({0,0});
            writeCell(r);
            continue;
        }
        finishGrid();
        if(kind==NSPresentationIntentKindCodeBlock){
            NSString *code=[doc.string substringWithRange:r];
            if(![code hasSuffix:@"\n"]) code=[code stringByAppendingString:@"\n"];
            auto box=mkCell(mkTable(1),0,0,codePanelBg,8.5);
            [box setWidth:.6 type:NSTextBlockValueTypeAbsolute forLayer:NSTextBlockLayerBorder];
            [box setBorderColor:borderInk];
            auto p=para(2,2);
            p.textBlocks=@[box];
            p.baseWritingDirection=NSWritingDirectionLeftToRight;
            p.lineSpacing=1.8;
            p.lineBreakMode=NSLineBreakByCharWrapping;
            [out appendAttributedString:mkText(code,[NSFont monospacedSystemFontOfSize:9.0 weight:NSFontWeightRegular],codeInk,p)];
            continue;
        }
        if(kind==NSPresentationIntentKindThematicBreak){
            auto p=para(4,8);
            p.alignment=NSTextAlignmentCenter;
            [out appendAttributedString:mkText(@"────────────────────────\n",[NSFont systemFontOfSize:9],mutedInk,p)];
            continue;
        }
        NSPresentationIntent *item=nil;
        unsigned depth=0;
        bool quote=false;
        for(NSPresentationIntent *parent=block.parentIntent;parent;parent=parent.parentIntent){
            if(parent.intentKind==NSPresentationIntentKindListItem){
                if(!item) item=parent;
                ++depth;
            }
            if(parent.intentKind==NSPresentationIntentKindBlockQuote) quote=true;
        }
        bool heading=kind==NSPresentationIntentKindHeader;
        CGFloat size=heading?(block.headerLevel==1?18.5:block.headerLevel==2?14.5:12.2):10.8;
        auto p=para(heading && out.length?10:0,heading?5:item?3.5:7);
        if(quote){
            auto box=mkCell(mkTable(1),0,0,quoteBg,7);
            [box setWidth:2.5 type:NSTextBlockValueTypeAbsolute forLayer:NSTextBlockLayerBorder edge:NSMinXEdge];
            [box setBorderColor:accent];
            p=para(0,0);
            p.textBlocks=@[box];
        }
        if(item){
            bool ordered=item.parentIntent.intentKind==NSPresentationIntentKindOrderedList;
            NSString *mark=ordered?[NSString stringWithFormat:@"%ld.",(long)item.ordinal]:(depth==1?@"•":@"◦");
            CGFloat left=4+MIN(depth-1,8u)*16;
            p.headIndent=left+(ordered?MAX(18.0,mark.length*7.0+5.0):14.0);
            p.firstLineHeadIndent=p.headIndent;
            if(![seenItems containsIndex:item.identity]){
                [seenItems addIndex:item.identity];
                p.firstLineHeadIndent=left;
                p.tabStops=@[[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:p.headIndent options:@{}]];
                [out appendAttributedString:mkText([mark stringByAppendingString:@"\t"],
                    [NSFont systemFontOfSize:ordered?10.5:11.5 weight:NSFontWeightSemibold],accent,p)];
            }
        }
        appendInlines(r,p,size,heading,heading?headingInk:ink);
        [out appendAttributedString:mkText(@"\n",[NSFont systemFontOfSize:size],heading?headingInk:ink,p)];
    }
    finishGrid();
    return out;
}

static inline NSData *runOnMain(NSData *(^work)(void)) {
    if(NSThread.isMainThread) return work();
    __block NSData *result=nil;
    __block std::string err;
    dispatch_sync(dispatch_get_main_queue(),^{
        @autoreleasepool {
            try { result=work(); }
            catch(const std::exception &e){ err=e.what(); }
        }
    });
    if(!err.empty()) throw std::runtime_error(err);
    return result;
}

static inline NSData *buildPDF(NSString *markdown) {
    return runOnMain(^NSData *{
        NSAttributedString *rich=renderPrintAttributed(markdown);
        const CGFloat pageW=612.0, pageH=792.0;
        const CGFloat marginX=54.0, marginTop=54.0, marginBottom=60.0;
        const CGFloat contentW=pageW-2.0*marginX, contentH=pageH-marginTop-marginBottom;

        NSTextStorage *storage=[[NSTextStorage alloc] initWithAttributedString:rich];
        NSLayoutManager *lm=[NSLayoutManager new];
        [storage addLayoutManager:lm];

        NSMutableArray<NSTextContainer *> *containers=[NSMutableArray new];
        for(NSUInteger page=0;page<500;++page){
            NSTextContainer *tc=[[NSTextContainer alloc] initWithContainerSize:NSMakeSize(contentW,contentH)];
            tc.lineFragmentPadding=0;
            [lm addTextContainer:tc];
            NSRange gr=[lm glyphRangeForTextContainer:tc];
            if(!gr.length){
                if(containers.count){
                    [lm removeTextContainerAtIndex:lm.textContainers.count-1];
                    break;
                }
                [containers addObject:tc];
                break;
            }
            [containers addObject:tc];
            if(NSMaxRange(gr)>=lm.numberOfGlyphs) break;
        }
        if(!containers.count) throw std::runtime_error("Could not paginate PDF.");

        CFMutableDataRef pdfData=CFDataCreateMutable(kCFAllocatorDefault,0);
        CGDataConsumerRef consumer=CGDataConsumerCreateWithCFData(pdfData);
        CGRect mediaBox=CGRectMake(0,0,pageW,pageH);
        CGContextRef ctx=CGPDFContextCreate(consumer,&mediaBox,nullptr);
        if(!ctx){
            if(consumer) CFRelease(consumer);
            if(pdfData) CFRelease(pdfData);
            throw std::runtime_error("Could not create PDF context.");
        }

        NSDictionary *footerAttrs=@{
            NSFontAttributeName:[NSFont systemFontOfSize:9.0 weight:NSFontWeightRegular],
            NSForegroundColorAttributeName:[NSColor colorWithSRGBRed:.42 green:.45 blue:.50 alpha:1]
        };
        NSAppearance *aqua=[NSAppearance appearanceNamed:NSAppearanceNameAqua];
        [aqua performAsCurrentDrawingAppearance:^{
            for(NSUInteger i=0;i<containers.count;++i) @autoreleasepool {
                NSTextContainer *tc=containers[i];
                NSRange gr=[lm glyphRangeForTextContainer:tc];
                CGPDFContextBeginPage(ctx,nullptr);
                CGContextSetRGBFillColor(ctx,1,1,1,1);
                CGContextFillRect(ctx,mediaBox);
                CGContextSaveGState(ctx);
                CGContextTranslateCTM(ctx,0,pageH);
                CGContextScaleCTM(ctx,1.0,-1.0);
                NSGraphicsContext *gc=[NSGraphicsContext graphicsContextWithCGContext:ctx flipped:YES];
                [NSGraphicsContext saveGraphicsState];
                [NSGraphicsContext setCurrentContext:gc];
                if(gr.length){
                    NSPoint origin=NSMakePoint(marginX,marginTop);
                    [lm drawBackgroundForGlyphRange:gr atPoint:origin];
                    [lm drawGlyphsForGlyphRange:gr atPoint:origin];
                }
                NSString *footer=[NSString stringWithFormat:@"Page %lu of %lu",(unsigned long)(i+1),(unsigned long)containers.count];
                NSSize fSize=[footer sizeWithAttributes:footerAttrs];
                [footer drawAtPoint:NSMakePoint((pageW-fSize.width)*0.5,pageH-34.0) withAttributes:footerAttrs];
                [NSGraphicsContext restoreGraphicsState];
                CGContextRestoreGState(ctx);
                CGPDFContextEndPage(ctx);
            }
        }];
        CGPDFContextClose(ctx);
        CGContextRelease(ctx);
        CGDataConsumerRelease(consumer);
        NSData *result=(__bridge_transfer NSData *)pdfData;
        if(!result.length) throw std::runtime_error("Could not render PDF.");
        return result;
    });
}

static inline NSData *buildDocOrRTF(NSString *markdown,NSAttributedStringDocumentType docType) {
    return runOnMain(^NSData *{
        NSAttributedString *rich=renderPrintAttributed(markdown);
        NSError *err=nil;
        NSData *data=[rich dataFromRange:NSMakeRange(0,rich.length)
                      documentAttributes:@{NSDocumentTypeDocumentAttribute:docType,
                                           NSBackgroundColorDocumentAttribute:NSColor.whiteColor}
                                   error:&err];
        if(!data.length) throw std::runtime_error(err?err.localizedDescription.UTF8String:"Could not render document.");
        return data;
    });
}

// ---------- Lightweight Markdown Block & Table Parser (for DOCX, XLSX, XLS, PPTX, HTML, CSV) ----------

struct SheetData {
    NSString *name=@"Sheet1";
    std::vector<std::vector<NSString *>> rows;
};

static inline std::vector<NSString *> splitPipeRow(NSString *line) {
    NSString *t=[line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if([t hasPrefix:@"|"]) t=[t substringFromIndex:1];
    if([t hasSuffix:@"|"] && ![t hasSuffix:@"\\|"]) t=[t substringToIndex:t.length-1];
    std::vector<NSString *> cells;
    NSMutableString *cur=[NSMutableString new];
    for(NSUInteger i=0;i<t.length;++i){
        unichar c=[t characterAtIndex:i];
        if(c=='\\' && i+1<t.length && [t characterAtIndex:i+1]=='|'){
            [cur appendString:@"|"]; ++i;
        }else if(c=='|'){
            NSString *val=[cur stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            val=[val stringByReplacingOccurrencesOfString:@"<br\\s*/?>" withString:@"\n"
                                                  options:NSRegularExpressionSearch|NSCaseInsensitiveSearch range:{0,val.length}];
            cells.push_back(val);
            [cur setString:@""];
        }else [cur appendFormat:@"%C",c];
    }
    NSString *val=[cur stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    val=[val stringByReplacingOccurrencesOfString:@"<br\\s*/?>" withString:@"\n"
                                          options:NSRegularExpressionSearch|NSCaseInsensitiveSearch range:{0,val.length}];
    cells.push_back(val);
    return cells;
}

static inline bool isTableSeparator(NSString *line) {
    NSString *t=[line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if(![t containsString:@"-"] || ![t containsString:@"|"]) return false;
    static NSRegularExpression *re=[NSRegularExpression regularExpressionWithPattern:@"^\\|?(?:\\s*:?-{2,}:?\\s*\\|)+\\s*:?-{2,}:?\\s*\\|?$" options:0 error:nil];
    return [re firstMatchInString:t options:0 range:{0,t.length}]!=nil;
}

static inline std::vector<std::vector<NSString *>> parseDelimited(NSString *text,unichar delim) {
    std::vector<std::vector<NSString *>> rows;
    std::vector<NSString *> row;
    NSMutableString *cell=[NSMutableString new];
    bool inQuote=false;
    for(NSUInteger i=0;i<text.length;++i){
        unichar c=[text characterAtIndex:i];
        if(inQuote){
            if(c=='"'){
                if(i+1<text.length && [text characterAtIndex:i+1]=='"'){
                    [cell appendString:@"\""]; ++i;
                }else inQuote=false;
            }else [cell appendFormat:@"%C",c];
        }else{
            if(c=='"' && !cell.length) inQuote=true;
            else if(c==delim){
                row.push_back([cell copy]);
                [cell setString:@""];
            }else if(c=='\r' || c=='\n'){
                if(c=='\r' && i+1<text.length && [text characterAtIndex:i+1]=='\n') ++i;
                row.push_back([cell copy]);
                [cell setString:@""];
                bool nonEmpty=false;
                for(NSString *v : row) if(v.length) { nonEmpty=true; break; }
                if(nonEmpty) rows.push_back(std::move(row));
                row.clear();
            }else [cell appendFormat:@"%C",c];
        }
    }
    if(cell.length || !row.empty()){
        row.push_back([cell copy]);
        bool nonEmpty=false;
        for(NSString *v : row) if(v.length) { nonEmpty=true; break; }
        if(nonEmpty) rows.push_back(std::move(row));
    }
    return rows;
}

static inline NSString *sanitizeSheetName(NSString *raw,NSMutableSet<NSString *> *used,NSUInteger index) {
    NSString *s=[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]?:@"";
    s=[s stringByReplacingOccurrencesOfString:@"[\\\\/?*\\[\\]:]+" withString:@" "
                                      options:NSRegularExpressionSearch range:{0,s.length}];
    s=[s stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" '"]];
    if(!s.length) s=[NSString stringWithFormat:@"Sheet%lu",(unsigned long)index];
    if(s.length>31) s=[s substringToIndex:31];
    NSString *candidate=s;
    NSUInteger suffix=2;
    while([used containsObject:candidate.lowercaseString]){
        NSString *tag=[NSString stringWithFormat:@" %lu",(unsigned long)suffix++];
        NSUInteger maxBase=31>tag.length?31-tag.length:1;
        candidate=[(s.length>maxBase?[s substringToIndex:maxBase]:s) stringByAppendingString:tag];
    }
    [used addObject:candidate.lowercaseString];
    return candidate;
}

static inline std::vector<SheetData> parseSheets(NSString *content) {
    std::vector<SheetData> sheets;
    NSMutableSet<NSString *> *used=[NSMutableSet new];
    NSArray<NSString *> *lines=[content componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    NSString *currentTitle=nil;
    // Pass 1: Extract Markdown tables (grouped by ## / # headings into multiple sheets).
    for(NSUInteger i=0;i<lines.count;){
        NSString *line=[lines[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if([line hasPrefix:@"#"]){
            NSString *h=[line stringByReplacingOccurrencesOfString:@"^#+\\s*" withString:@"" options:NSRegularExpressionSearch range:{0,line.length}];
            h=[h stringByReplacingOccurrencesOfString:@"[*_`~]+" withString:@"" options:NSRegularExpressionSearch range:{0,h.length}];
            if(h.length) currentTitle=h;
            ++i; continue;
        }
        if([line containsString:@"|"] && i+1<lines.count && isTableSeparator(lines[i+1])){
            SheetData sheet;
            sheet.name=sanitizeSheetName(currentTitle,used,sheets.size()+1);
            currentTitle=nil;
            sheet.rows.push_back(splitPipeRow(lines[i]));
            i+=2;
            while(i<lines.count){
                NSString *r=[lines[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if(!r.length || ![r containsString:@"|"] || isTableSeparator(r)) break;
                sheet.rows.push_back(splitPipeRow(lines[i]));
                ++i;
            }
            sheets.push_back(std::move(sheet));
            continue;
        }
        ++i;
    }
    if(!sheets.empty()) return sheets;

    // Pass 2: Try CSV or TSV if the content looks delimited (ignoring outer code fences).
    NSString *trimmed=[content stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if([trimmed hasPrefix:@"```"]){
        NSRange nl=[trimmed rangeOfString:@"\n"];
        if(nl.location!=NSNotFound){
            trimmed=[trimmed substringFromIndex:NSMaxRange(nl)];
            if([trimmed hasSuffix:@"```"]) trimmed=[trimmed substringToIndex:trimmed.length-3];
            trimmed=[trimmed stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        }
    }
    NSUInteger commas=0,tabs=0;
    for(NSUInteger i=0;i<trimmed.length;++i){
        unichar c=[trimmed characterAtIndex:i];
        if(c==',') ++commas;
        else if(c=='\t') ++tabs;
    }
    if(tabs>0 || commas>=2){
        auto rows=parseDelimited(trimmed,tabs>commas?'\t':',');
        if(!rows.empty()){
            SheetData sheet;
            sheet.name=sanitizeSheetName(currentTitle,used,1);
            sheet.rows=std::move(rows);
            sheets.push_back(std::move(sheet));
            return sheets;
        }
    }

    // Pass 3: Fallback — put non-empty lines into a single clean column (or Key / Value if "Key: Value").
    SheetData sheet;
    sheet.name=sanitizeSheetName(currentTitle,used,1);
    for(NSString *line in lines){
        NSString *t=[line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if(!t.length) continue;
        sheet.rows.push_back({t});
    }
    if(sheet.rows.empty()) sheet.rows.push_back({@""});
    sheets.push_back(std::move(sheet));
    return sheets;
}

static inline bool parseNumber(NSString *raw,double &value) {
    NSString *t=[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if(!t.length || t.length>32) return false;
    // Strip thousands commas only when matching a clean numeric literal.
    static NSRegularExpression *re=[NSRegularExpression regularExpressionWithPattern:
        @"^[+-]?(?:\\d{1,3}(?:,\\d{3})+|\\d+)(?:\\.\\d+)?$" options:0 error:nil];
    if(![re firstMatchInString:t options:0 range:{0,t.length}]) return false;
    NSString *clean=[t stringByReplacingOccurrencesOfString:@"," withString:@""];
    const char *cstr=clean.UTF8String;
    char *end=nullptr;
    double v=strtod(cstr,&end);
    if(!end || *end!='\0' || !std::isfinite(v)) return false;
    value=v;
    return true;
}

static inline NSString *colLetters(NSUInteger col) {
    NSMutableString *s=[NSMutableString new];
    NSUInteger n=col+1;
    while(n>0){
        --n;
        [s insertString:[NSString stringWithFormat:@"%c",(char)('A'+(n%26))] atIndex:0];
        n/=26;
    }
    return s;
}

// ---------- Genuine OOXML .xlsx Builder ----------

static inline NSData *buildXLSX(NSString *content) {
    auto sheets=parseSheets(content);
    NSMutableArray<NSString *> *shared=[NSMutableArray new];
    NSMutableDictionary<NSString *,NSNumber *> *sharedIndex=[NSMutableDictionary new];
    auto intern=[&](NSString *str)->NSUInteger {
        NSNumber *existing=sharedIndex[str];
        if(existing) return existing.unsignedIntegerValue;
        NSUInteger idx=shared.count;
        [shared addObject:str];
        sharedIndex[str]=@(idx);
        return idx;
    };

    std::vector<ZipEntry> entries;
    NSMutableString *contentTypes=[NSMutableString stringWithString:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
         "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
         "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
         "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
         "<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
         "<Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>"
         "<Override PartName=\"/xl/sharedStrings.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml\"/>"];
    NSMutableString *workbook=[NSMutableString stringWithString:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
         "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" "
         "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets>"];
    NSMutableString *wbRels=[NSMutableString stringWithString:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
         "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
         "<Relationship Id=\"rIdStyles\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"
         "<Relationship Id=\"rIdStrings\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings\" Target=\"sharedStrings.xml\"/>"];

    for(size_t si=0;si<sheets.size();++si){
        const auto &sheet=sheets[si];
        NSUInteger id=si+1;
        [contentTypes appendFormat:@"<Override PartName=\"/xl/worksheets/sheet%lu.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>",(unsigned long)id];
        [workbook appendFormat:@"<sheet name=\"%@\" sheetId=\"%lu\" r:id=\"rId%lu\"/>",xmlEscape(sheet.name),(unsigned long)id,(unsigned long)id];
        [wbRels appendFormat:@"<Relationship Id=\"rId%lu\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet%lu.xml\"/>",(unsigned long)id,(unsigned long)id];

        size_t maxCols=0;
        for(const auto &r : sheet.rows) maxCols=std::max(maxCols,r.size());
        std::vector<double> widths(maxCols,10.0);
        for(const auto &r : sheet.rows){
            for(size_t c=0;c<r.size();++c){
                NSString *v=r[c];
                NSUInteger longest=0;
                for(NSString *part in [v componentsSeparatedByString:@"\n"]) longest=MAX(longest,part.length);
                widths[c]=std::min(52.0,std::max(widths[c],double(longest)+4.0));
            }
        }

        NSMutableString *xml=[NSMutableString stringWithString:
            @"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
             "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
             "<sheetViews><sheetView workbookViewId=\"0\">"];
        if(sheet.rows.size()>1)
            [xml appendString:@"<pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/>"];
        [xml appendString:@"</sheetView></sheetViews>"];
        if(maxCols){
            [xml appendString:@"<cols>"];
            for(size_t c=0;c<maxCols;++c)
                [xml appendFormat:@"<col min=\"%zu\" max=\"%zu\" width=\"%.1f\" customWidth=\"1\"/>",c+1,c+1,widths[c]];
            [xml appendString:@"</cols>"];
        }
        [xml appendString:@"<sheetData>"];
        for(size_t r=0;r<sheet.rows.size();++r){
            [xml appendFormat:@"<row r=\"%zu\">",r+1];
            const auto &row=sheet.rows[r];
            for(size_t c=0;c<row.size();++c){
                NSString *raw=row[c];
                // Strip simple Markdown bold markers inside table cells.
                NSString *cell=[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if(cell.length>=4 && [cell hasPrefix:@"**"] && [cell hasSuffix:@"**"])
                    cell=[cell substringWithRange:NSMakeRange(2,cell.length-4)];
                NSString *addr=[NSString stringWithFormat:@"%@%zu",colLetters(c),r+1];
                int style=r==0?1:(r%2==0?2:0);
                double num=0;
                if([cell hasPrefix:@"="] && cell.length>1){
                    [xml appendFormat:@"<c r=\"%@\" s=\"%d\"><f>%@</f></c>",addr,style,xmlEscape([cell substringFromIndex:1])];
                }else if(parseNumber(cell,num)){
                    [xml appendFormat:@"<c r=\"%@\" s=\"%d\"><v>%.15g</v></c>",addr,style,num];
                }else if([cell.uppercaseString isEqual:@"TRUE"] || [cell.uppercaseString isEqual:@"FALSE"]){
                    [xml appendFormat:@"<c r=\"%@\" s=\"%d\" t=\"b\"><v>%d</v></c>",addr,style,[cell.uppercaseString isEqual:@"TRUE"]?1:0];
                }else{
                    NSUInteger sidx=intern(cell);
                    [xml appendFormat:@"<c r=\"%@\" s=\"%d\" t=\"s\"><v>%lu</v></c>",addr,style,(unsigned long)sidx];
                }
            }
            [xml appendString:@"</row>"];
        }
        [xml appendString:@"</sheetData></worksheet>"];
        entries.push_back({"xl/worksheets/sheet"+std::to_string(id)+".xml",utf8(xml)});
    }

    [contentTypes appendString:@"</Types>"];
    [workbook appendString:@"</sheets></workbook>"];
    [wbRels appendString:@"</Relationships>"];

    NSMutableString *ss=[NSMutableString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
         "<sst xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" count=\"%lu\" uniqueCount=\"%lu\">",
         (unsigned long)shared.count,(unsigned long)shared.count];
    for(NSString *s in shared)
        [ss appendFormat:@"<si><t xml:space=\"preserve\">%@</t></si>",xmlEscape(s)];
    [ss appendString:@"</sst>"];

    NSString *rels=@"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/>"
        "</Relationships>";
    NSString *styles=@"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        "<styleSheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
        "<fonts count=\"2\">"
        "<font><sz val=\"11\"/><color rgb=\"FF1F2328\"/><name val=\"Calibri\"/></font>"
        "<font><b/><sz val=\"11\"/><color rgb=\"FFFFFFFF\"/><name val=\"Calibri\"/></font>"
        "</fonts>"
        "<fills count=\"4\">"
        "<fill><patternFill patternType=\"none\"/></fill>"
        "<fill><patternFill patternType=\"gray125\"/></fill>"
        "<fill><patternFill patternType=\"solid\"><fgColor rgb=\"FF1B4B82\"/><bgColor indexed=\"64\"/></patternFill></fill>"
        "<fill><patternFill patternType=\"solid\"><fgColor rgb=\"FFF5F8FC\"/><bgColor indexed=\"64\"/></patternFill></fill>"
        "</fills>"
        "<borders count=\"2\">"
        "<border><left/><right/><top/><bottom/><diagonal/></border>"
        "<border>"
        "<left style=\"thin\"><color rgb=\"FFD0D7DE\"/></left>"
        "<right style=\"thin\"><color rgb=\"FFD0D7DE\"/></right>"
        "<top style=\"thin\"><color rgb=\"FFD0D7DE\"/></top>"
        "<bottom style=\"thin\"><color rgb=\"FFD0D7DE\"/></bottom>"
        "<diagonal/></border>"
        "</borders>"
        "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>"
        "<cellXfs count=\"3\">"
        "<xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"1\" xfId=\"0\" applyBorder=\"1\" applyAlignment=\"1\"><alignment vertical=\"top\" wrapText=\"1\"/></xf>"
        "<xf numFmtId=\"0\" fontId=\"1\" fillId=\"2\" borderId=\"1\" xfId=\"0\" applyFont=\"1\" applyFill=\"1\" applyBorder=\"1\" applyAlignment=\"1\"><alignment vertical=\"center\" wrapText=\"1\"/></xf>"
        "<xf numFmtId=\"0\" fontId=\"0\" fillId=\"3\" borderId=\"1\" xfId=\"0\" applyFill=\"1\" applyBorder=\"1\" applyAlignment=\"1\"><alignment vertical=\"top\" wrapText=\"1\"/></xf>"
        "</cellXfs></styleSheet>";

    entries.push_back({"[Content_Types].xml",utf8(contentTypes)});
    entries.push_back({"_rels/.rels",utf8(rels)});
    entries.push_back({"xl/workbook.xml",utf8(workbook)});
    entries.push_back({"xl/_rels/workbook.xml.rels",utf8(wbRels)});
    entries.push_back({"xl/styles.xml",utf8(styles)});
    entries.push_back({"xl/sharedStrings.xml",utf8(ss)});
    return buildZip(entries);
}

// ---------- Genuine Binary Excel 97-2003 (.xls, OLE2 CFB + BIFF8) ----------

static inline void putU16(std::vector<uint8_t> &b,uint16_t v) {
    b.push_back(uint8_t(v&0xFF)); b.push_back(uint8_t((v>>8)&0xFF));
}
static inline void putU32(std::vector<uint8_t> &b,uint32_t v) {
    b.push_back(uint8_t(v&0xFF)); b.push_back(uint8_t((v>>8)&0xFF));
    b.push_back(uint8_t((v>>16)&0xFF)); b.push_back(uint8_t((v>>24)&0xFF));
}
static inline void putF64(std::vector<uint8_t> &b,double v) {
    uint8_t raw[8]; std::memcpy(raw,&v,8);
    b.insert(b.end(),raw,raw+8);
}
static inline void biffRec(std::vector<uint8_t> &out,uint16_t type,const std::vector<uint8_t> &payload) {
    putU16(out,type);
    putU16(out,uint16_t(payload.size()));
    out.insert(out.end(),payload.begin(),payload.end());
}

static inline NSData *buildXLS(NSString *content) {
    auto sheets=parseSheets(content);
    std::vector<uint8_t> wb;
    auto bof=[](uint16_t substream){
        std::vector<uint8_t> p;
        putU16(p,0x0600); putU16(p,substream); putU16(p,0x0DBB); putU16(p,0x07CC);
        putU32(p,0); putU32(p,0x0006);
        return p;
    };
    biffRec(wb,0x0809,bof(0x0005)); // Workbook Globals BOF
    { std::vector<uint8_t> p; putU16(p,0x04B0); biffRec(wb,0x0042,p); } // CODEPAGE UTF-16LE
    {
        std::vector<uint8_t> p;
        putU16(p,0x00F0); putU16(p,0x0060); putU16(p,0x3800); putU16(p,0x2000);
        putU16(p,0x0038); putU16(p,0); putU16(p,0); putU16(p,1); putU16(p,0x0258);
        biffRec(wb,0x003D,p); // WINDOW1
    }
    auto addFont=[&](uint16_t weight){
        std::vector<uint8_t> p;
        putU16(p,200); // 10pt
        putU16(p,0); putU16(p,0x7FFF); putU16(p,weight);
        putU16(p,0); p.push_back(0); p.push_back(0); p.push_back(0); p.push_back(0);
        const char *face="Arial";
        p.push_back(5); p.push_back(0); // len=5, compressed ASCII
        p.insert(p.end(),face,face+5);
        biffRec(wb,0x0031,p);
    };
    addFont(400); addFont(700); addFont(400); addFont(400); // fonts 0..3 (font 1 is bold)
    // 15 required style XFs (0..14) + default cell XF (15) + bold header cell XF (16)
    for(int i=0;i<17;++i){
        std::vector<uint8_t> p;
        bool styleXF=i<15;
        uint16_t fontIdx=(i==16)?1:0;
        putU16(p,fontIdx); putU16(p,0);
        putU16(p,styleXF?0xFFF5:0x0001);
        putU16(p,0x0020); // align general, top/bottom
        putU16(p,0x0000);
        putU16(p,0x0000);
        putU32(p,0x00000000);
        putU32(p,(i==16)?0x000020C0:0x000020C0);
        biffRec(wb,0x00E0,p);
    }
    { std::vector<uint8_t> p; putU16(p,0x8000); p.push_back(0); p.push_back(0xFF); biffRec(wb,0x0293,p); } // STYLE

    std::vector<size_t> boundOffsets;
    for(const auto &sheet : sheets){
        NSString *name=sheet.name.length>31?[sheet.name substringToIndex:31]:sheet.name;
        std::vector<uint8_t> p;
        putU32(p,0); // placeholder for worksheet BOF offset
        putU16(p,0x0000); // visible worksheet
        p.push_back(uint8_t(name.length));
        p.push_back(0x01); // UTF-16LE
        for(NSUInteger k=0;k<name.length;++k) putU16(p,[name characterAtIndex:k]);
        boundOffsets.push_back(wb.size()+4);
        biffRec(wb,0x0085,p);
    }
    biffRec(wb,0x000A,{}); // Globals EOF

    for(size_t si=0;si<sheets.size();++si){
        const auto &sheet=sheets[si];
        uint32_t offset=uint32_t(wb.size());
        std::memcpy(&wb[boundOffsets[si]],&offset,4);
        biffRec(wb,0x0809,bof(0x0010)); // Worksheet BOF
        uint32_t rowCount=uint32_t(std::min<size_t>(sheet.rows.size(),65535));
        uint16_t colCount=0;
        for(size_t r=0;r<rowCount;++r) colCount=uint16_t(std::max<size_t>(colCount,std::min<size_t>(sheet.rows[r].size(),255)));
        {
            std::vector<uint8_t> p;
            putU32(p,0); putU32(p,rowCount); putU16(p,0); putU16(p,colCount); putU16(p,0);
            biffRec(wb,0x0200,p); // DIMENSIONS
        }
        for(uint16_t c=0;c<colCount;++c){
            NSUInteger longest=8;
            for(size_t r=0;r<rowCount;++r) if(c<sheet.rows[r].size()) longest=MAX(longest,sheet.rows[r][c].length);
            uint16_t w=uint16_t(std::min<NSUInteger>(longest+4,48)*256);
            std::vector<uint8_t> p;
            putU16(p,c); putU16(p,c); putU16(p,w); putU16(p,15); putU16(p,0); putU16(p,0);
            biffRec(wb,0x007D,p); // COLINFO
        }
        for(uint32_t r=0;r<rowCount;++r){
            uint16_t xf=(r==0)?16:15;
            const auto &row=sheet.rows[r];
            for(uint16_t c=0;c<std::min<size_t>(row.size(),255);++c){
                NSString *cell=[row[c] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if(cell.length>=4 && [cell hasPrefix:@"**"] && [cell hasSuffix:@"**"])
                    cell=[cell substringWithRange:NSMakeRange(2,cell.length-4)];
                double num=0;
                if(parseNumber(cell,num)){
                    std::vector<uint8_t> p;
                    putU16(p,uint16_t(r)); putU16(p,c); putU16(p,xf); putF64(p,num);
                    biffRec(wb,0x0203,p); // NUMBER
                }else{
                    NSUInteger len=MIN(cell.length,(NSUInteger)3500);
                    std::vector<uint8_t> p;
                    putU16(p,uint16_t(r)); putU16(p,c); putU16(p,xf);
                    putU16(p,uint16_t(len));
                    p.push_back(0x01); // UTF-16LE
                    for(NSUInteger k=0;k<len;++k) putU16(p,[cell characterAtIndex:k]);
                    biffRec(wb,0x0204,p); // LABEL
                }
            }
        }
        biffRec(wb,0x000A,{}); // Sheet EOF
    }

    // Pad Workbook stream to >= 4096 bytes so it stays out of MiniFAT.
    if(wb.size()<4096) wb.resize(4096,0);
    const uint32_t wbSize=uint32_t(wb.size());
    const uint32_t streamSectors=(wbSize+511)/512;
    wb.resize(size_t(streamSectors)*512,0);
    const uint32_t dirSid=streamSectors;
    // Calculate FAT sectors needed to cover streamSectors + 1 (dir) + fatSectors.
    uint32_t fatSectors=1;
    while((streamSectors+1+fatSectors)>fatSectors*128) ++fatSectors;
    if(fatSectors>109) throw std::runtime_error("Spreadsheet exceeds .xls size limit; use .xlsx instead.");

    std::vector<uint8_t> cfb;
    cfb.reserve(size_t(1+streamSectors+1+fatSectors)*512);
    // OLE2 Header (512 bytes)
    const uint8_t sig[8]={0xD0,0xCF,0x11,0xE0,0xA1,0xB1,0x1A,0xE1};
    cfb.insert(cfb.end(),sig,sig+8);
    cfb.insert(cfb.end(),16,0); // CLSID
    putU16(cfb,0x003E); putU16(cfb,0x0003); putU16(cfb,0xFFFE);
    putU16(cfb,9); putU16(cfb,6);
    cfb.insert(cfb.end(),6,0);
    putU32(cfb,0); // total dir sectors (0 for v3)
    putU32(cfb,fatSectors);
    putU32(cfb,dirSid);
    putU32(cfb,0);
    putU32(cfb,4096); // mini stream cutoff
    putU32(cfb,0xFFFFFFFE); // first minifat
    putU32(cfb,0);
    putU32(cfb,0xFFFFFFFE); // first difat
    putU32(cfb,0);
    for(uint32_t i=0;i<109;++i) putU32(cfb,i<fatSectors?(dirSid+1+i):0xFFFFFFFF);
    // Workbook stream sectors
    cfb.insert(cfb.end(),wb.begin(),wb.end());
    // Directory sector (512 bytes: Root Entry + Workbook + 2 empty)
    auto putDirEntry=[&](const char *asciiName,uint8_t objType,uint32_t child,uint32_t startSid,uint32_t size){
        std::vector<uint8_t> d(128,0);
        size_t len=strlen(asciiName);
        for(size_t i=0;i<len;++i) d[i*2]=uint8_t(asciiName[i]);
        uint16_t nameBytes=uint16_t((len+1)*2);
        d[64]=nameBytes&0xFF; d[65]=(nameBytes>>8)&0xFF;
        d[66]=objType; d[67]=1; // Black
        uint32_t none=0xFFFFFFFF;
        std::memcpy(&d[68],&none,4); std::memcpy(&d[72],&none,4); std::memcpy(&d[76],&child,4);
        std::memcpy(&d[116],&startSid,4); std::memcpy(&d[120],&size,4);
        cfb.insert(cfb.end(),d.begin(),d.end());
    };
    putDirEntry("Root Entry",5,1,0xFFFFFFFE,0);
    putDirEntry("Workbook",2,0xFFFFFFFF,0,wbSize);
    cfb.insert(cfb.end(),256,0);
    // FAT sectors
    std::vector<uint32_t> fat(size_t(fatSectors)*128,0xFFFFFFFF);
    for(uint32_t i=0;i<streamSectors;++i) fat[i]=(i+1<streamSectors)?(i+1):0xFFFFFFFE;
    fat[dirSid]=0xFFFFFFFE;
    for(uint32_t i=0;i<fatSectors;++i) fat[dirSid+1+i]=0xFFFFFFFD;
    for(uint32_t v : fat) putU32(cfb,v);
    return [NSData dataWithBytes:cfb.data() length:cfb.size()];
}

// ---------- Genuine OOXML .docx Builder ----------

static inline void appendDocxInlines(NSMutableString *xml,NSString *text,bool forceBold=false,NSString *colorHex=nil) {
    if(!text.length) return;
    // Parse inline **bold**, *italic*, `code`, ~~strike~~ cleanly.
    NSUInteger i=0,n=text.length;
    auto emitRun=[&](NSString *chunk,bool b,bool it,bool code,bool strike){
        if(!chunk.length) return;
        [xml appendString:@"<w:r><w:rPr>"];
        if(code){
            [xml appendString:@"<w:rFonts w:ascii=\"Menlo\" w:hAnsi=\"Menlo\" w:cs=\"Menlo\"/>"
                               "<w:sz w:val=\"19\"/><w:szCs w:val=\"19\"/>"
                               "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"EEF2F6\"/>"];
        }
        if(b || forceBold) [xml appendString:@"<w:b/><w:bCs/>"];
        if(it) [xml appendString:@"<w:i/><w:iCs/>"];
        if(strike) [xml appendString:@"<w:strike/>"];
        if(colorHex.length) [xml appendFormat:@"<w:color w:val=\"%@\"/>",colorHex];
        [xml appendFormat:@"</w:rPr><w:t xml:space=\"preserve\">%@</w:t></w:r>",xmlEscape(chunk)];
    };
    NSMutableString *plain=[NSMutableString new];
    auto flushPlain=[&](){ if(plain.length){ emitRun(plain,false,false,false,false); [plain setString:@""]; } };
    while(i<n){
        unichar c=[text characterAtIndex:i];
        if(c=='`'){
            NSRange end=[text rangeOfString:@"`" options:0 range:NSMakeRange(i+1,n-i-1)];
            if(end.location!=NSNotFound){
                flushPlain();
                emitRun([text substringWithRange:NSMakeRange(i+1,end.location-i-1)],false,false,true,false);
                i=end.location+1; continue;
            }
        }
        if(c=='*' && i+1<n && [text characterAtIndex:i+1]=='*'){
            NSRange end=[text rangeOfString:@"**" options:0 range:NSMakeRange(i+2,n-i-2)];
            if(end.location!=NSNotFound){
                flushPlain();
                emitRun([text substringWithRange:NSMakeRange(i+2,end.location-i-2)],true,false,false,false);
                i=end.location+2; continue;
            }
        }
        if(c=='~' && i+1<n && [text characterAtIndex:i+1]=='~'){
            NSRange end=[text rangeOfString:@"~~" options:0 range:NSMakeRange(i+2,n-i-2)];
            if(end.location!=NSNotFound){
                flushPlain();
                emitRun([text substringWithRange:NSMakeRange(i+2,end.location-i-2)],false,false,false,true);
                i=end.location+2; continue;
            }
        }
        if(c=='*' && (i+1<n && [text characterAtIndex:i+1]!=' ')){
            NSRange end=[text rangeOfString:@"*" options:0 range:NSMakeRange(i+1,n-i-1)];
            if(end.location!=NSNotFound && end.location>i+1){
                flushPlain();
                emitRun([text substringWithRange:NSMakeRange(i+1,end.location-i-1)],false,true,false,false);
                i=end.location+1; continue;
            }
        }
        [plain appendFormat:@"%C",c];
        ++i;
    }
    flushPlain();
}

static inline NSData *buildDOCX(NSString *markdown) {
    NSArray<NSString *> *lines=[markdown componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    NSMutableString *body=[NSMutableString new];
    for(NSUInteger i=0;i<lines.count;){
        NSString *raw=lines[i];
        NSString *t=[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if(!t.length){ ++i; continue; }

        // Fenced code block
        if([t hasPrefix:@"```"] || [t hasPrefix:@"~~~"]){
            NSString *fence=[t hasPrefix:@"```"]?@"```":@"~~~";
            NSMutableArray<NSString *> *codeLines=[NSMutableArray new];
            ++i;
            while(i<lines.count){
                NSString *ct=[lines[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if([ct hasPrefix:fence]){ ++i; break; }
                [codeLines addObject:lines[i]];
                ++i;
            }
            [body appendString:@"<w:p><w:pPr><w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F4F6F8\"/>"
                                "<w:pBdr><w:top w:val=\"single\" w:sz=\"4\" w:space=\"4\" w:color=\"D0D7DE\"/>"
                                "<w:bottom w:val=\"single\" w:sz=\"4\" w:space=\"4\" w:color=\"D0D7DE\"/>"
                                "<w:left w:val=\"single\" w:sz=\"4\" w:space=\"6\" w:color=\"D0D7DE\"/>"
                                "<w:right w:val=\"single\" w:sz=\"4\" w:space=\"6\" w:color=\"D0D7DE\"/></w:pBdr>"
                                "<w:spacing w:before=\"100\" w:after=\"140\" w:line=\"260\" w:lineRule=\"auto\"/></w:pPr>"];
            for(NSUInteger k=0;k<codeLines.count;++k){
                if(k>0) [body appendString:@"<w:r><w:br/></w:r>"];
                [body appendFormat:@"<w:r><w:rPr><w:rFonts w:ascii=\"Menlo\" w:hAnsi=\"Menlo\" w:cs=\"Menlo\"/>"
                                    "<w:sz w:val=\"18\"/><w:szCs w:val=\"18\"/><w:color w:val=\"24292F\"/></w:rPr>"
                                    "<w:t xml:space=\"preserve\">%@</w:t></w:r>",xmlEscape(codeLines[k])];
            }
            [body appendString:@"</w:p>"];
            continue;
        }

        // Markdown table
        if([t containsString:@"|"] && i+1<lines.count && isTableSeparator(lines[i+1])){
            std::vector<std::vector<NSString *>> rows;
            rows.push_back(splitPipeRow(lines[i]));
            i+=2;
            while(i<lines.count){
                NSString *rt=[lines[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if(!rt.length || ![rt containsString:@"|"] || isTableSeparator(rt)) break;
                rows.push_back(splitPipeRow(lines[i]));
                ++i;
            }
            size_t cols=0;
            for(const auto &r : rows) cols=std::max(cols,r.size());
            if(cols){
                [body appendString:@"<w:tbl><w:tblPr><w:tblW w:w=\"5000\" w:type=\"pct\"/>"
                                    "<w:tblBorders>"
                                    "<w:top w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D0D7DE\"/>"
                                    "<w:left w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D0D7DE\"/>"
                                    "<w:bottom w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D0D7DE\"/>"
                                    "<w:right w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D0D7DE\"/>"
                                    "<w:insideH w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D0D7DE\"/>"
                                    "<w:insideV w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D0D7DE\"/>"
                                    "</w:tblBorders>"
                                    "<w:tblCellMar><w:top w:w=\"90\" w:type=\"dxa\"/><w:left w:w=\"120\" w:type=\"dxa\"/>"
                                    "<w:bottom w:w=\"90\" w:type=\"dxa\"/><w:right w:w=\"120\" w:type=\"dxa\"/></w:tblCellMar>"
                                    "</w:tblPr>"];
                for(size_t r=0;r<rows.size();++r){
                    [body appendString:@"<w:tr><w:trPr><w:cantSplit/>"];
                    if(r==0) [body appendString:@"<w:tblHeader/>"];
                    [body appendString:@"</w:trPr>"];
                    for(size_t c=0;c<cols;++c){
                        NSString *val=c<rows[r].size()?rows[r][c]:@"";
                        NSString *fill=r==0?@"E8F0FA":(r%2==0?@"F8FAFC":@"FFFFFF");
                        [body appendFormat:@"<w:tc><w:tcPr><w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"%@\"/></w:tcPr>"
                                            "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"0\"/>%@</w:pPr>",
                                            fill,hasRTL(val)?@"<w:bidi/>":@""];
                        appendDocxInlines(body,val,r==0,r==0?@"0F3868":nil);
                        [body appendString:@"</w:p></w:tc>"];
                    }
                    [body appendString:@"</w:tr>"];
                }
                [body appendString:@"</w:tbl><w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"120\"/></w:pPr></w:p>"];
            }
            continue;
        }

        // Heading (# .. ####)
        if([t hasPrefix:@"#"]){
            NSUInteger lvl=0;
            while(lvl<t.length && lvl<4 && [t characterAtIndex:lvl]=='#') ++lvl;
            if(lvl<t.length && [t characterAtIndex:lvl]==' '){
                NSString *h=[[t substringFromIndex:lvl] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                [body appendFormat:@"<w:p><w:pPr><w:pStyle w:val=\"Heading%lu\"/>%@</w:pPr>",
                                    (unsigned long)lvl,hasRTL(h)?@"<w:bidi/>":@""];
                appendDocxInlines(body,h,true,@"0F3868");
                [body appendString:@"</w:p>"];
                ++i; continue;
            }
        }

        // Horizontal rule
        if([t isEqual:@"---"] || [t isEqual:@"***"] || [t isEqual:@"___"]){
            [body appendString:@"<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"D0D7DE\"/></w:pBdr>"
                                "<w:spacing w:before=\"120\" w:after=\"120\"/></w:pPr></w:p>"];
            ++i; continue;
        }

        // Blockquote
        if([t hasPrefix:@">"]){
            NSString *q=[[t substringFromIndex:1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            [body appendFormat:@"<w:p><w:pPr><w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F0F6FC\"/>"
                                "<w:pBdr><w:left w:val=\"single\" w:sz=\"18\" w:space=\"8\" w:color=\"2463EB\"/></w:pBdr>"
                                "<w:ind w:left=\"240\"/><w:spacing w:before=\"60\" w:after=\"100\"/>%@</w:pPr>",
                                hasRTL(q)?@"<w:bidi/>":@""];
            appendDocxInlines(body,q,false,@"334155");
            [body appendString:@"</w:p>"];
            ++i; continue;
        }

        // Bullet or numbered list item
        static NSRegularExpression *bulletRe=[NSRegularExpression regularExpressionWithPattern:@"^(\\s*)([-*+]|\\d+\\.)\\s+(.+)$" options:0 error:nil];
        NSTextCheckingResult *lm=[bulletRe firstMatchInString:raw options:0 range:{0,raw.length}];
        if(lm){
            NSUInteger indent=[lm rangeAtIndex:1].length;
            NSString *marker=[raw substringWithRange:[lm rangeAtIndex:2]];
            NSString *item=[raw substringWithRange:[lm rangeAtIndex:3]];
            NSUInteger left=360+MIN(indent/2,(NSUInteger)4)*300;
            NSString *prefix=([marker isEqual:@"-"]||[marker isEqual:@"*"]||[marker isEqual:@"+"])?@"•  ":[marker stringByAppendingString:@"  "];
            [body appendFormat:@"<w:p><w:pPr><w:ind w:left=\"%lu\" w:hanging=\"220\"/>"
                                "<w:spacing w:before=\"20\" w:after=\"60\"/>%@</w:pPr>"
                                "<w:r><w:rPr><w:b/><w:color w:val=\"1D5BBF\"/></w:rPr><w:t xml:space=\"preserve\">%@</w:t></w:r>",
                                (unsigned long)left,hasRTL(item)?@"<w:bidi/>":@"",xmlEscape(prefix)];
            appendDocxInlines(body,item);
            [body appendString:@"</w:p>"];
            ++i; continue;
        }

        // Normal paragraph (join consecutive plain lines)
        NSMutableString *para=[t mutableCopy];
        ++i;
        while(i<lines.count){
            NSString *nt=[lines[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if(!nt.length || [nt hasPrefix:@"#"] || [nt hasPrefix:@"```"] || [nt hasPrefix:@"~~~"] ||
               [nt hasPrefix:@">"] || [nt isEqual:@"---"] || [nt isEqual:@"***"] ||
               [bulletRe firstMatchInString:lines[i] options:0 range:{0,lines[i].length}] ||
               ([nt containsString:@"|"] && i+1<lines.count && isTableSeparator(lines[i+1]))) break;
            [para appendFormat:@" %@",nt];
            ++i;
        }
        [body appendFormat:@"<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"140\" w:line=\"276\" w:lineRule=\"auto\"/>%@</w:pPr>",
                            hasRTL(para)?@"<w:bidi/>":@""];
        appendDocxInlines(body,para);
        [body appendString:@"</w:p>"];
    }

    NSString *document=[NSString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
         "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">"
         "<w:body>%@<w:sectPr><w:pgSz w:w=\"12240\" w:h=\"15840\"/>"
         "<w:pgMar w:top=\"1080\" w:right=\"1080\" w:bottom=\"1080\" w:left=\"1080\"/></w:sectPr></w:body></w:document>",body];
    NSString *styles=@"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        "<w:styles xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">"
        "<w:docDefaults><w:rPrDefault><w:rPr>"
        "<w:rFonts w:ascii=\"Calibri\" w:hAnsi=\"Calibri\" w:cs=\"Arial\"/>"
        "<w:sz w:val=\"22\"/><w:szCs w:val=\"22\"/><w:color w:val=\"1F2328\"/>"
        "</w:rPr></w:rPrDefault></w:docDefaults>"
        "<w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/></w:style>"
        "<w:style w:type=\"paragraph\" w:styleId=\"Heading1\"><w:name w:val=\"heading 1\"/><w:basedOn w:val=\"Normal\"/>"
        "<w:pPr><w:keepNext/><w:spacing w:before=\"280\" w:after=\"120\"/></w:pPr>"
        "<w:rPr><w:b/><w:color w:val=\"0F3868\"/><w:sz w:val=\"38\"/><w:szCs w:val=\"38\"/></w:rPr></w:style>"
        "<w:style w:type=\"paragraph\" w:styleId=\"Heading2\"><w:name w:val=\"heading 2\"/><w:basedOn w:val=\"Normal\"/>"
        "<w:pPr><w:keepNext/><w:spacing w:before=\"240\" w:after=\"100\"/></w:pPr>"
        "<w:rPr><w:b/><w:color w:val=\"0F3868\"/><w:sz w:val=\"30\"/><w:szCs w:val=\"30\"/></w:rPr></w:style>"
        "<w:style w:type=\"paragraph\" w:styleId=\"Heading3\"><w:name w:val=\"heading 3\"/><w:basedOn w:val=\"Normal\"/>"
        "<w:pPr><w:keepNext/><w:spacing w:before=\"180\" w:after=\"80\"/></w:pPr>"
        "<w:rPr><w:b/><w:color w:val=\"1D4E89\"/><w:sz w:val=\"25\"/><w:szCs w:val=\"25\"/></w:rPr></w:style>"
        "<w:style w:type=\"paragraph\" w:styleId=\"Heading4\"><w:name w:val=\"heading 4\"/><w:basedOn w:val=\"Normal\"/>"
        "<w:pPr><w:keepNext/><w:spacing w:before=\"140\" w:after=\"60\"/></w:pPr>"
        "<w:rPr><w:b/><w:color w:val=\"1D4E89\"/><w:sz w:val=\"23\"/><w:szCs w:val=\"23\"/></w:rPr></w:style>"
        "</w:styles>";
    NSString *ct=@"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
        "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
        "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
        "<Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/>"
        "<Override PartName=\"/word/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml\"/>"
        "</Types>";
    NSString *rels=@"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/>"
        "</Relationships>";
    NSString *docRels=@"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"
        "</Relationships>";

    return buildZip({
        {"[Content_Types].xml",utf8(ct)},
        {"_rels/.rels",utf8(rels)},
        {"word/_rels/document.xml.rels",utf8(docRels)},
        {"word/styles.xml",utf8(styles)},
        {"word/document.xml",utf8(document)}
    });
}

// ---------- Genuine OOXML .pptx Builder ----------

static inline NSData *buildPPTX(NSString *markdown) {
    struct Slide { NSString *title=@""; NSMutableArray<NSString *> *bullets=[NSMutableArray new]; };
    std::vector<Slide> slides;
    auto pushNew=[&](NSString *title){
        Slide s; s.title=title?:@"";
        slides.push_back(s);
    };
    for(NSString *line in [markdown componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]){
        NSString *t=[line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if(!t.length) continue;
        if([t isEqual:@"---"] || [t isEqual:@"***"]){
            if(!slides.empty() && (slides.back().title.length || slides.back().bullets.count)) pushNew(@"");
            continue;
        }
        if([t hasPrefix:@"#"]){
            NSString *h=[t stringByReplacingOccurrencesOfString:@"^#+\\s*" withString:@"" options:NSRegularExpressionSearch range:{0,t.length}];
            h=[h stringByReplacingOccurrencesOfString:@"[*_`~]+" withString:@"" options:NSRegularExpressionSearch range:{0,h.length}];
            if(slides.empty() || slides.back().title.length || slides.back().bullets.count) pushNew(h);
            else slides.back().title=h;
            continue;
        }
        if(slides.empty()) pushNew(@"Presentation");
        NSString *clean=[t stringByReplacingOccurrencesOfString:@"^(?:[-*+]|\\d+\\.)\\s+" withString:@"" options:NSRegularExpressionSearch range:{0,t.length}];
        clean=[clean stringByReplacingOccurrencesOfString:@"[*_`~]+" withString:@"" options:NSRegularExpressionSearch range:{0,clean.length}];
        [slides.back().bullets addObject:clean];
    }
    if(slides.empty()) pushNew(@"Presentation");

    std::vector<ZipEntry> entries;
    NSMutableString *ct=[NSMutableString stringWithString:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
         "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
         "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
         "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
         "<Override PartName=\"/ppt/presentation.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml\"/>"
         "<Override PartName=\"/ppt/slideMasters/slideMaster1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml\"/>"
         "<Override PartName=\"/ppt/slideLayouts/slideLayout1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml\"/>"
         "<Override PartName=\"/ppt/theme/theme1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.theme+xml\"/>"];
    NSMutableString *presRels=[NSMutableString stringWithString:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
         "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
         "<Relationship Id=\"rIdMaster\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster\" Target=\"slideMasters/slideMaster1.xml\"/>"];
    NSMutableString *sldIds=[NSMutableString new];

    for(size_t i=0;i<slides.size();++i){
        NSUInteger num=i+1;
        [ct appendFormat:@"<Override PartName=\"/ppt/slides/slide%lu.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slide+xml\"/>",(unsigned long)num];
        [presRels appendFormat:@"<Relationship Id=\"rId%lu\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide\" Target=\"slides/slide%lu.xml\"/>",(unsigned long)num,(unsigned long)num];
        [sldIds appendFormat:@"<p:sldId id=\"%lu\" r:id=\"rId%lu\"/>",(unsigned long)(256+i),(unsigned long)num];

        NSMutableString *paras=[NSMutableString new];
        for(NSString *b in slides[i].bullets){
            [paras appendFormat:@"<a:p><a:pPr marL=\"228600\" indent=\"-228600\"%s><a:spcBef><a:spcPts val=\"800\"/></a:spcBef><a:buChar char=\"•\"/></a:pPr>"
                                 "<a:r><a:rPr lang=\"en-US\" sz=\"2000\"><a:solidFill><a:srgbClr val=\"1F2328\"/></a:solidFill></a:rPr>"
                                 "<a:t>%@</a:t></a:r></a:p>",hasRTL(b)?" rtl=\"1\"":"",xmlEscape(b)];
        }
        if(!paras.length) [paras appendString:@"<a:p><a:endParaRPr lang=\"en-US\"/></a:p>"];
        NSString *slideXML=[NSString stringWithFormat:
            @"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
             "<p:sld xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" "
             "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" "
             "xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\">"
             "<p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>"
             "<p:grpSpPr/>"
             "<p:sp><p:nvSpPr><p:cNvPr id=\"2\" name=\"Title\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>"
             "<p:spPr><a:xfrm><a:off x=\"685800\" y=\"457200\"/><a:ext cx=\"10820400\" cy=\"1000000\"/></a:xfrm>"
             "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr>"
             "<p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:pPr%s/><a:r><a:rPr lang=\"en-US\" sz=\"3400\" b=\"1\">"
             "<a:solidFill><a:srgbClr val=\"0F3868\"/></a:solidFill></a:rPr><a:t>%@</a:t></a:r></a:p></p:txBody></p:sp>"
             "<p:sp><p:nvSpPr><p:cNvPr id=\"3\" name=\"Content\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>"
             "<p:spPr><a:xfrm><a:off x=\"685800\" y=\"1600200\"/><a:ext cx=\"10820400\" cy=\"4800600\"/></a:xfrm>"
             "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr>"
             "<p:txBody><a:bodyPr wrap=\"square\"/><a:lstStyle/>%@</p:txBody></p:sp>"
             "</p:spTree></p:cSld></p:sld>",
             hasRTL(slides[i].title)?" rtl=\"1\"":"",xmlEscape(slides[i].title),paras];
        NSString *slideRels=@"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
            "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/>"
            "</Relationships>";
        entries.push_back({"ppt/slides/slide"+std::to_string(num)+".xml",utf8(slideXML)});
        entries.push_back({"ppt/slides/_rels/slide"+std::to_string(num)+".xml.rels",utf8(slideRels)});
    }
    [ct appendString:@"</Types>"];
    [presRels appendString:@"</Relationships>"];

    NSString *pres=[NSString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
         "<p:presentation xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" "
         "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" "
         "xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\">"
         "<p:sldMasterIdLst><p:sldMasterId id=\"2147483648\" r:id=\"rIdMaster\"/></p:sldMasterIdLst>"
         "<p:sldIdLst>%@</p:sldIdLst>"
         "<p:sldSz cx=\"12192000\" cy=\"6858000\"/>"
         "<p:notesSz cx=\"6858000\" cy=\"9144000\"/></p:presentation>",sldIds];
    NSString *rootRels=@"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"ppt/presentation.xml\"/>"
        "</Relationships>";
    NSString *master=@"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        "<p:sldMaster xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" "
        "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" "
        "xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\">"
        "<p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val=\"FFFFFF\"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>"
        "<p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld>"
        "<p:clrMap bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" accent2=\"accent2\" "
        "accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" hlink=\"hlink\" folHlink=\"folHlink\"/>"
        "<p:sldLayoutIdLst><p:sldLayoutId id=\"2147483649\" r:id=\"rId1\"/></p:sldLayoutIdLst></p:sldMaster>";
    NSString *masterRels=@"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/>"
        "<Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme\" Target=\"../theme/theme1.xml\"/>"
        "</Relationships>";
    NSString *layout=@"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        "<p:sldLayout xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" "
        "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" "
        "xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" type=\"blank\">"
        "<p:cSld name=\"Blank\"><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld></p:sldLayout>";
    NSString *layoutRels=@"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster\" Target=\"../slideMasters/slideMaster1.xml\"/>"
        "</Relationships>";
    NSString *theme=@"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        "<a:theme xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" name=\"Anees\">"
        "<a:themeElements><a:clrScheme name=\"Anees\">"
        "<a:dk1><a:srgbClr val=\"1F2328\"/></a:dk1><a:lt1><a:srgbClr val=\"FFFFFF\"/></a:lt1>"
        "<a:dk2><a:srgbClr val=\"0F3868\"/></a:dk2><a:lt2><a:srgbClr val=\"F4F6F8\"/></a:lt2>"
        "<a:accent1><a:srgbClr val=\"1D5BBF\"/></a:accent1><a:accent2><a:srgbClr val=\"0F766E\"/></a:accent2>"
        "<a:accent3><a:srgbClr val=\"D97706\"/></a:accent3><a:accent4><a:srgbClr val=\"7C3AED\"/></a:accent4>"
        "<a:accent5><a:srgbClr val=\"0284C7\"/></a:accent5><a:accent6><a:srgbClr val=\"DC2626\"/></a:accent6>"
        "<a:hlink><a:srgbClr val=\"1D5BBF\"/></a:hlink><a:folHlink><a:srgbClr val=\"6D28D9\"/></a:folHlink>"
        "</a:clrScheme>"
        "<a:fontScheme name=\"Anees\"><a:majorFont><a:latin typeface=\"Helvetica Neue\"/><a:ea typeface=\"\"/><a:cs typeface=\"Arial\"/></a:majorFont>"
        "<a:minorFont><a:latin typeface=\"Helvetica Neue\"/><a:ea typeface=\"\"/><a:cs typeface=\"Arial\"/></a:minorFont></a:fontScheme>"
        "<a:fmtScheme name=\"Anees\"><a:fillStyleLst><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:fillStyleLst>"
        "<a:lnStyleLst><a:ln w=\"9525\"><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:ln></a:lnStyleLst>"
        "<a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst>"
        "<a:bgFillStyleLst><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:bgFillStyleLst></a:fmtScheme>"
        "</a:themeElements></a:theme>";

    entries.push_back({"[Content_Types].xml",utf8(ct)});
    entries.push_back({"_rels/.rels",utf8(rootRels)});
    entries.push_back({"ppt/presentation.xml",utf8(pres)});
    entries.push_back({"ppt/_rels/presentation.xml.rels",utf8(presRels)});
    entries.push_back({"ppt/slideMasters/slideMaster1.xml",utf8(master)});
    entries.push_back({"ppt/slideMasters/_rels/slideMaster1.xml.rels",utf8(masterRels)});
    entries.push_back({"ppt/slideLayouts/slideLayout1.xml",utf8(layout)});
    entries.push_back({"ppt/slideLayouts/_rels/slideLayout1.xml.rels",utf8(layoutRels)});
    entries.push_back({"ppt/theme/theme1.xml",utf8(theme)});
    return buildZip(entries);
}

// ---------- CSV / TSV Builder ----------

static inline NSData *buildDelimited(NSString *content,NSString *sep,bool addBOMIfUnicode) {
    NSString *trimmed=[content stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // If content is already raw CSV/TSV without Markdown table syntax, preserve it cleanly.
    bool hasPipeTable=false;
    NSArray<NSString *> *lines=[trimmed componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    for(NSUInteger i=0;i+1<lines.count;++i)
        if([lines[i] containsString:@"|"] && isTableSeparator(lines[i+1])){ hasPipeTable=true; break; }
    NSMutableString *out=[NSMutableString new];
    if(hasPipeTable){
        auto sheets=parseSheets(trimmed);
        for(size_t si=0;si<sheets.size();++si){
            if(si>0) [out appendString:@"\n"];
            for(const auto &row : sheets[si].rows){
                for(size_t c=0;c<row.size();++c){
                    if(c>0) [out appendString:sep];
                    NSString *val=row[c];
                    bool quote=[val containsString:sep] || [val containsString:@"\""] || [val containsString:@"\n"];
                    if(quote) [out appendFormat:@"\"%@\"",[val stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""]];
                    else [out appendString:val];
                }
                [out appendString:@"\n"];
            }
        }
    }else{
        [out appendString:trimmed];
        if(out.length && ![out hasSuffix:@"\n"]) [out appendString:@"\n"];
    }
    NSMutableData *data=[NSMutableData new];
    bool nonASCII=false;
    for(NSUInteger i=0;i<out.length;++i) if([out characterAtIndex:i]>127){ nonASCII=true; break; }
    if(addBOMIfUnicode && nonASCII){
        const uint8_t bom[3]={0xEF,0xBB,0xBF};
        [data appendBytes:bom length:3];
    }
    [data appendData:utf8(out)];
    return data;
}

// ---------- Clean Self-Contained HTML5 Builder ----------

static inline NSData *buildHTML(NSString *content,NSString *title) {
    NSString *trimmed=[content stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if([trimmed.lowercaseString hasPrefix:@"<!doctype html"] || [trimmed.lowercaseString hasPrefix:@"<html"])
        return utf8(content);
    NSMutableString *body=[NSMutableString new];
    NSArray<NSString *> *lines=[content componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    auto inlineHTML=[](NSString *s){
        NSString *e=htmlEscape(s);
        e=[e stringByReplacingOccurrencesOfString:@"`([^`]+)`" withString:@"<code>$1</code>" options:NSRegularExpressionSearch range:{0,e.length}];
        e=[e stringByReplacingOccurrencesOfString:@"\\*\\*([^*]+)\\*\\*" withString:@"<strong>$1</strong>" options:NSRegularExpressionSearch range:{0,e.length}];
        e=[e stringByReplacingOccurrencesOfString:@"\\*([^*]+)\\*" withString:@"<em>$1</em>" options:NSRegularExpressionSearch range:{0,e.length}];
        return e;
    };
    for(NSUInteger i=0;i<lines.count;){
        NSString *t=[lines[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if(!t.length){ ++i; continue; }
        if([t hasPrefix:@"```"]){
            NSMutableArray *code=[NSMutableArray new];
            ++i;
            while(i<lines.count && ![[lines[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] hasPrefix:@"```"])
                [code addObject:lines[i++]];
            if(i<lines.count) ++i;
            [body appendFormat:@"<pre><code>%@</code></pre>\n",htmlEscape([code componentsJoinedByString:@"\n"])];
            continue;
        }
        if([t containsString:@"|"] && i+1<lines.count && isTableSeparator(lines[i+1])){
            auto hdr=splitPipeRow(lines[i]);
            i+=2;
            [body appendString:@"<table><thead><tr>"];
            for(NSString *h : hdr) [body appendFormat:@"<th>%@</th>",inlineHTML(h)];
            [body appendString:@"</tr></thead><tbody>\n"];
            while(i<lines.count){
                NSString *rt=[lines[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if(!rt.length || ![rt containsString:@"|"] || isTableSeparator(rt)) break;
                [body appendString:@"<tr>"];
                for(NSString *c : splitPipeRow(lines[i])) [body appendFormat:@"<td>%@</td>",inlineHTML(c)];
                [body appendString:@"</tr>\n"];
                ++i;
            }
            [body appendString:@"</tbody></table>\n"];
            continue;
        }
        if([t hasPrefix:@"#"]){
            NSUInteger lvl=0;
            while(lvl<t.length && lvl<4 && [t characterAtIndex:lvl]=='#') ++lvl;
            if(lvl<t.length && [t characterAtIndex:lvl]==' '){
                [body appendFormat:@"<h%lu>%@</h%lu>\n",(unsigned long)lvl,inlineHTML([[t substringFromIndex:lvl] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]),(unsigned long)lvl];
                ++i; continue;
            }
        }
        if([t hasPrefix:@">"]){
            [body appendFormat:@"<blockquote>%@</blockquote>\n",inlineHTML([[t substringFromIndex:1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet])];
            ++i; continue;
        }
        if([t hasPrefix:@"- "] || [t hasPrefix:@"* "]){
            [body appendString:@"<ul>\n"];
            while(i<lines.count){
                NSString *lt=[lines[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if(![lt hasPrefix:@"- "] && ![lt hasPrefix:@"* "]) break;
                [body appendFormat:@"<li>%@</li>\n",inlineHTML([lt substringFromIndex:2])];
                ++i;
            }
            [body appendString:@"</ul>\n"];
            continue;
        }
        [body appendFormat:@"<p>%@</p>\n",inlineHTML(t)];
        ++i;
    }
    NSString *page=[NSString stringWithFormat:
        @"<!DOCTYPE html>\n<html lang=\"en\" dir=\"auto\"><head><meta charset=\"UTF-8\">"
         "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
         "<title>%@</title>"
         "<style>body{font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif;max-width:820px;margin:40px auto;padding:0 24px;line-height:1.65;color:#1f2328;}"
         "h1,h2,h3,h4{color:#0f3868;margin-top:1.4em;}pre{background:#f4f6f8;border:1px solid #d0d7de;border-radius:8px;padding:14px;overflow-x:auto;}"
         "code{font-family:Menlo,Consolas,monospace;font-size:.9em;background:#eef2f6;padding:2px 5px;border-radius:4px;}pre code{background:none;padding:0;}"
         "table{border-collapse:collapse;width:100%%;margin:16px 0;}th,td{border:1px solid #d0d7de;padding:8px 11px;text-align:start;}"
         "th{background:#e8f0fa;color:#0f3868;}tr:nth-child(even) td{background:#f8fafc;}"
         "blockquote{border-inline-start:3px solid #2463eb;background:#f0f6fc;margin:14px 0;padding:10px 14px;}</style>"
         "</head><body>\n%@</body></html>\n",htmlEscape(title?:@"Document"),body];
    return utf8(page);
}
} // namespace detail

static inline NSData *generateBytes(NSString *content,NSString *filename,bool plainForTxt=false) {
    NSString *cleanName=sanitizeFilename(filename,@"txt");
    NSString *ext=cleanName.pathExtension.lowercaseString;
    NSString *text=content?:@"";
    if([ext isEqual:@"pdf"]) return detail::buildPDF(text);
    if([ext isEqual:@"docx"]) return detail::buildDOCX(text);
    if([ext isEqual:@"doc"]) return detail::buildDocOrRTF(text,NSDocFormatTextDocumentType);
    if([ext isEqual:@"rtf"]) return detail::buildDocOrRTF(text,NSRTFTextDocumentType);
    if([ext isEqual:@"xlsx"]) return detail::buildXLSX(text);
    if([ext isEqual:@"xls"]) return detail::buildXLS(text);
    if([ext isEqual:@"pptx"]) return detail::buildPPTX(text);
    if([ext isEqual:@"csv"]) return detail::buildDelimited(text,@",",true);
    if([ext isEqual:@"tsv"]) return detail::buildDelimited(text,@"\t",false);
    if([ext isEqual:@"html"] || [ext isEqual:@"htm"]) return detail::buildHTML(text,[cleanName stringByDeletingPathExtension]);
    if(plainForTxt && ([ext isEqual:@"txt"] || [ext isEqual:@"text"])){
        NSData *plainData=detail::runOnMain(^NSData *{
            return detail::utf8(markdown::plain(markdown::render(text,false)));
        });
        return plainData;
    }
    return detail::utf8(text);
}

static inline NSURL *exportsRoot(NSURL *historyDirectory) {
    NSURL *base=historyDirectory?:[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
    NSURL *dir=[base URLByAppendingPathComponent:historyDirectory?@"Exports":@"AneesExports" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES
                                            attributes:@{NSFilePosixPermissions:@(0700)} error:nil];
    return dir;
}

static inline BOOL materialize(AneesGeneratedFile *file,NSURL *historyDirectory,bool plainForTxt=false) {
    if(!file || !file.name.length) return NO;
    try {
        NSData *bytes=generateBytes(file.content,file.name,plainForTxt);
        if(!bytes.length) return NO;
        NSURL *folder=[exportsRoot(historyDirectory) URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        NSError *err=nil;
        if(![NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES
                                                    attributes:@{NSFilePosixPermissions:@(0700)} error:&err])
            return NO;
        NSURL *dest=[folder URLByAppendingPathComponent:sanitizeFilename(file.name,file.ext)];
        if(![bytes writeToURL:dest options:NSDataWritingAtomic error:&err]) return NO;
        [NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions:@(0600)} ofItemAtPath:dest.path error:nil];
        file.path=dest.path;
        file.byteSize=bytes.length;
        file.inProgress=NO;
        return YES;
    } catch(const std::exception &) {
        return NO;
    }
}

// Build all generated files for a completed reply. Supports explicit <anees-file> tags
// AND automatic fallback if a file format was requested and the model wrote plain Markdown.
static inline NSArray<AneesGeneratedFile *> *finalizeReply(NSString *body,NSString *prompt,const Request &req,NSURL *historyDirectory) {
    auto parsed=parseReply(body,NO);
    NSMutableArray<AneesGeneratedFile *> *out=[NSMutableArray new];
    if(parsed.files.count){
        for(AneesGeneratedFile *f in parsed.files){
            if(!f.content.length) continue;
            if(materialize(f,historyDirectory,false)) [out addObject:f];
        }
        return [out copy];
    }
    if(!req.active()) return @[];
    NSString *trimmed=[body stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if(trimmed.length<20) return @[];
    // Do not auto-wrap an explicit refusal or apology into a fake file.
    if(qweb::planner::has(trimmed,@"^(?:i(?:'m| am) sorry|sorry,? i (?:can(?:not|'t)|am unable)|i cannot (?:generate|create|export|provide) (?:a |an )?(?:pdf|docx?|xlsx?|file))"))
        return @[];
    for(NSUInteger i=0;i<req.formats.count;++i){
        NSString *ext=req.formats[i];
        AneesGeneratedFile *f=[AneesGeneratedFile new];
        f.name=(i==0 && req.explicitName.length && [req.explicitName.pathExtension.lowercaseString isEqual:ext])?
            req.explicitName:deriveFilename(trimmed,prompt,ext);
        f.ext=ext;
        f.content=trimmed;
        f.fromTag=NO;
        if(materialize(f,historyDirectory,true)) [out addObject:f];
    }
    return [out copy];
}
} // namespace qexport
