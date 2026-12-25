#pragma once
#include <sys/stat.h>

// Exercise native file generation, format validation, security sanitization,
// transcript cards, history round-trip, and optional live model generation.
@implementation LocalChat (ExportChecks)
- (BOOL)checkExport:(BOOL)live {
    auto require=[](bool ok,const char *why){
        if(!ok) throw std::runtime_error(why);
    };
    require(!historyDirectory && !rememberSelection,"Isolated export test setup");

    // 1. Request detection (English, Arabic, multi-format, explicit filenames, and negatives).
    for(NSArray *row in @[
        @[@"Generate a PDF of the C++ beginner tutorial",@"pdf"],
        @[@"Create a DOCX report about solar panels",@"docx"],
        @[@"Export this as a .doc file",@"doc"],
        @[@"Make an Excel spreadsheet (.xlsx) with a monthly budget",@"xlsx"],
        @[@"Save the table as an .xls file",@"xls"],
        @[@"Convert our notes to a Markdown (.md) file",@"md"],
        @[@"Create a PowerPoint presentation about Mars",@"pptx"],
        @[@"Export this list as CSV",@"csv"],
        @[@"Create budget.xlsx with income and expenses",@"xlsx"],
        @[@"Generate config.json for the server",@"json"],
        @[@"Save this code as hello.cpp",@"cpp"],
        @[@"اعملي ملف pdf عن لغة C++",@"pdf"],
        @[@"حوله لملف وورد",@"docx"],
        @[@"اعمل شيت اكسيل للميزانية",@"xlsx"]
    ]){
        auto req=qexport::detectRequest(row[0]);
        require(req.active() && [req.formats containsObject:row[1]],[row[0] UTF8String]);
    }
    auto both=qexport::detectRequest(@"Give me both a PDF and a DOCX of this guide.");
    require(both.active() && [both.formats containsObject:@"pdf"] && [both.formats containsObject:@"docx"],
            "Multi-format detection");
    auto named=qexport::detectRequest(@"Create report_2026.pdf from the summary.");
    require(named.active() && [named.explicitName isEqual:@"report_2026.pdf"],"Explicit filename detection");
    for(NSString *neg in @[
        @"What is a PDF?",
        @"Can Anees generate PDF files?",
        @"Which documents can Anees read?",
        @"Write a Python script to generate a PDF using fpdf2",
        @"/wiki Generate and export files",
        @"Explain how C++ classes work."
    ]){
        require(!qexport::detectRequest(neg).active(),[neg UTF8String]);
    }
    input.string=@"Generate a PDF of the C++ tutorial";
    [self previewWeb];
    require([webPreview.stringValue containsString:@"Generate file on send"] &&
            [webPreview.stringValue containsString:@"PDF"], "Preview bar for file generation");
    require(![self useWiki:@"Anees, can you create a PDF of the C++ tutorial?"],
            "Direct file request should not route to wiki");
    require([self useWiki:@"Can Anees generate PDF files?"],
            "Capability question should route to wiki");

    // 2. Security & filename sanitization.
    require([qexport::sanitizeFilename(@"../../etc/passwd.pdf",@"txt") isEqual:@"passwd.pdf"],"Path traversal");
    require([qexport::sanitizeFilename(@".hidden",@"md") isEqual:@"hidden.md"],"Leading dot");
    require([qexport::sanitizeFilename(@"bad:name*?.docx",@"txt") isEqual:@"bad_name.docx"],"Unsafe chars");
    require(qexport::canOpenDirectly(@"pdf") && qexport::canOpenDirectly(@"docx") &&
            qexport::canOpenDirectly(@"xlsx") && qexport::canOpenDirectly(@"xls") &&
            qexport::canOpenDirectly(@"doc") && qexport::canOpenDirectly(@"md"),"Document direct open");
    require(!qexport::canOpenDirectly(@"sh") && !qexport::canOpenDirectly(@"command") &&
            !qexport::canOpenDirectly(@"py") && !qexport::canOpenDirectly(@"app") &&
            !qexport::canOpenDirectly(@"scpt") && !qexport::canOpenDirectly(@"plist"),"Script direct open block");

    // 3. Multi-format generation and round-trip verification.
    NSString *docSample=
        @"# The Ultimate Beginner's Guide to C++\n\n"
         "## 1. What is C++?\n\n"
         "C++ is a **high-performance** language with `direct` memory control. مرحباً بالعالم.\n\n"
         "- Game engines\n- Operating systems\n\n"
         "```cpp\n#include <iostream>\nint main() {\n    std::cout << \"Hello, World!\\n\";\n    return 0;\n}\n```\n\n"
         "| Type | Size | Example |\n| --- | --- | --- |\n| int | 4 | 42 |\n| double | 8 | 3.14 |\n\n"
         "> Always initialize your variables.\n";
    NSString *sheetSample=
        @"## Monthly Budget\n\n"
         "| Category | Planned | Actual |\n| --- | --- | --- |\n"
         "| Housing | 1500 | 1500 |\n| Food | 500 | 460 |\n| Total | =SUM(B2:B3) | =SUM(C2:C3) |\n\n"
         "## الملاحظات\n\n"
         "| Item | Status |\n| --- | --- |\n| Savings | TRUE |\n| Notes | مصروفات الشهر |\n";
    NSString *slideSample=
        @"# Mission Overview\n- Launch window 2026\n- Autonomous navigation\n\n"
         "## Scientific Goals\n- Map water ice\n- Measure atmosphere\n";

    auto never=[]{ return false; };
    // PDF (verify Letter page size, real margins on all 4 sides, footer, and multi-page pagination)
    NSData *pdfBytes=qexport::generateBytes(docSample,@"Cpp_Guide.pdf");
    PDFDocument *pdfDoc=[[PDFDocument alloc] initWithData:pdfBytes];
    require(pdfDoc && pdfDoc.pageCount>=1,"Generated PDF invalid");
    PDFPage *firstPage=[pdfDoc pageAtIndex:0];
    NSRect mediaBox=[firstPage boundsForBox:kPDFDisplayBoxMediaBox];
    require(fabs(mediaBox.size.width-612.0)<1.0 && fabs(mediaBox.size.height-792.0)<1.0,"PDF page size not Letter");
    // Verify text sits inside the 54pt left/right/top margins (PDF coordinates: origin bottom-left).
    PDFSelection *headingSel=[pdfDoc findString:@"Ultimate Beginner" withOptions:0].firstObject;
    NSRect headingRect=headingSel?[headingSel boundsForPage:firstPage]:NSZeroRect;
    require(headingRect.origin.x>=50.0 && NSMaxX(headingRect)<=612.0-50.0 &&
            NSMaxY(headingRect)<=792.0-48.0,"PDF text ran into page margins");
    NSString *pdfText=qfiles::docs::pdf(pdfBytes,never);
    require([pdfText containsString:@"Ultimate Beginner"] && [pdfText containsString:@"#include <iostream>"] &&
            [pdfText containsString:@"3.14"] && [pdfText containsString:@"Page 1 of 1"],"PDF round-trip text");
    // Verify multi-page pagination produces multiple properly sized pages.
    NSMutableString *longDoc=[NSMutableString new];
    for(int k=1;k<=12;++k) [longDoc appendFormat:@"## Section %d\n\n%@\n\n",k,docSample];
    NSData *multiPdf=qexport::generateBytes(longDoc,@"Long_Guide.pdf");
    PDFDocument *multiDoc=[[PDFDocument alloc] initWithData:multiPdf];
    require(multiDoc && multiDoc.pageCount>=2,"Multi-page PDF pagination failed");
    NSString *multiText=qfiles::docs::pdf(multiPdf,never);
    require([multiText containsString:@"Section 1"] && [multiText containsString:@"Section 12"] &&
            [multiText containsString:@"Page 2 of "],"Multi-page PDF text or footer missing");

    // DOCX
    NSData *docxBytes=qexport::generateBytes(docSample,@"Cpp_Guide.docx");
    NSString *docxText=qfiles::docs::office(docxBytes,@"docx",never);
    require([docxText containsString:@"Ultimate Beginner"] && [docxText containsString:@"#include <iostream>"] &&
            [docxText containsString:@"مرحباً بالعالم"] && [docxText containsString:@"3.14"],"DOCX round-trip text");

    // DOC (OLE2 binary)
    NSData *docBytes=qexport::generateBytes(docSample,@"Cpp_Guide.doc");
    const uint8_t oleSig[8]={0xD0,0xCF,0x11,0xE0,0xA1,0xB1,0x1A,0xE1};
    require(docBytes.length>2048 && memcmp(docBytes.bytes,oleSig,8)==0,"DOC OLE2 header");

    // XLSX (multi-sheet OOXML)
    NSData *xlsxBytes=qexport::generateBytes(sheetSample,@"Budget.xlsx");
    NSString *xlsxText=qfiles::docs::office(xlsxBytes,@"xlsx",never);
    require([xlsxText containsString:@"[Sheet 1]"] && [xlsxText containsString:@"[Sheet 2]"] &&
            [xlsxText containsString:@"Housing"] && [xlsxText containsString:@"1500"] &&
            [xlsxText containsString:@"مصروفات الشهر"],"XLSX multi-sheet round-trip");

    // XLS (OLE2 + BIFF8)
    NSData *xlsBytes=qexport::generateBytes(sheetSample,@"Budget.xls");
    require(xlsBytes.length>=5120 && memcmp(xlsBytes.bytes,oleSig,8)==0,"XLS OLE2 header");
    const uint8_t biffBof[6]={0x09,0x08,0x10,0x00,0x00,0x06};
    require(memmem(xlsBytes.bytes,xlsBytes.length,biffBof,sizeof(biffBof))!=nullptr,"XLS BIFF8 BOF");

    // PPTX
    NSData *pptxBytes=qexport::generateBytes(slideSample,@"Mission.pptx");
    NSString *pptxText=qfiles::docs::office(pptxBytes,@"pptx",never);
    require([pptxText containsString:@"[Slide 1]"] && [pptxText containsString:@"[Slide 2]"] &&
            [pptxText containsString:@"Mission Overview"] && [pptxText containsString:@"Map water ice"],"PPTX round-trip");

    // CSV, TSV, HTML, RTF, MD, JSON, CPP
    NSData *csvBytes=qexport::generateBytes(sheetSample,@"Budget.csv");
    require(csvBytes.length>3 && ((const uint8_t *)csvBytes.bytes)[0]==0xEF,"CSV UTF-8 BOM for Arabic");
    NSString *csvStr=[[NSString alloc] initWithData:csvBytes encoding:NSUTF8StringEncoding];
    require([csvStr containsString:@"Housing,1500,1500"],"CSV rows");
    NSData *htmlBytes=qexport::generateBytes(docSample,@"Guide.html");
    NSString *htmlStr=[[NSString alloc] initWithData:htmlBytes encoding:NSUTF8StringEncoding];
    require([htmlStr containsString:@"<!DOCTYPE html>"] && [htmlStr containsString:@"<table>"],"HTML generation");
    NSData *rtfBytes=qexport::generateBytes(docSample,@"Guide.rtf");
    NSString *rtfStr=[[NSString alloc] initWithData:rtfBytes encoding:NSASCIIStringEncoding];
    require([rtfStr hasPrefix:@"{\\rtf1"],"RTF header");
    NSData *mdBytes=qexport::generateBytes(docSample,@"Guide.md");
    require([[[NSString alloc] initWithData:mdBytes encoding:NSUTF8StringEncoding] isEqual:docSample],"MD passthrough");
    NSData *cppBytes=qexport::generateBytes(@"int main() { return 0; }\n",@"hello.cpp");
    require([[[NSString alloc] initWithData:cppBytes encoding:NSUTF8StringEncoding] containsString:@"int main"],"Code format");

    // 4. Streaming parser, nested code fences, transcript cards, permissions & history round-trip.
    NSURL *tmpDir=testChatDirectory(NSUUID.UUID.UUIDString);
    @try {
        NSString *partialBody=@"Here is your guide:\n\n<anees-file name=\"Cpp_Guide.pdf\">\n# Intro\n```cpp\nint x = 1;\n```";
        auto partialParsed=qexport::parseReply(partialBody,YES);
        require(partialParsed.files.count==1 && partialParsed.files.firstObject.inProgress &&
                [partialParsed.files.firstObject.content containsString:@"int x = 1;"],"Streaming partial tag");
        NSString *fullBody=[NSString stringWithFormat:@"Here is your C++ PDF.\n\n<anees-file name=\"Cpp_Guide.pdf\">\n%@\n</anees-file>",docSample];
        auto finalized=qexport::finalizeReply(fullBody,@"Create a PDF",qexport::detectRequest(@"Create a PDF"),tmpDir);
        require(finalized.count==1 && finalized.firstObject.path.length && finalized.firstObject.byteSize>1000,"Materialize tagged PDF");
        struct stat st{};
        require(!lstat(finalized.firstObject.path.UTF8String,&st) && (st.st_mode&07777)==0600,"Generated file mode 0600");

        // Fallback generation when model forgets <anees-file> tags.
        auto fallback=qexport::finalizeReply(docSample,@"Give me a DOCX",qexport::detectRequest(@"Give me a DOCX"),tmpDir);
        require(fallback.count==1 && [fallback.firstObject.ext isEqual:@"docx"] && !fallback.firstObject.fromTag,"Fallback DOCX");
        auto refusal=qexport::finalizeReply(@"I cannot generate a PDF file directly.",@"Create a PDF",qexport::detectRequest(@"Create a PDF"),tmpDir);
        require(refusal.count==0,"Must not wrap refusal into file");

        // Transcript rendering, preview toggle, link callbacks, copy cleanup, and history validation.
        [transcript reset];
        [transcript begin:@"Create a PDF" thinking:NO];
        [transcript push:fullBody endsThinking:NO];
        transcript.current.generatedFiles=finalized;
        [transcript finish:nil];
        require(![chat.string containsString:@"<anees-file"] && [chat.string containsString:@"Cpp_Guide.pdf"] &&
                [chat.string containsString:@"Save As…"] && [chat.string containsString:@"Open"] &&
                [chat.string containsString:@"Reveal in Finder"] && [chat.string containsString:@"▸ Preview"],
                "Transcript file card rendering");
        require(![transcript.current.source containsString:@"<anees-file"] &&
                [transcript.current.source containsString:@"Ultimate Beginner"],"Clean copy source");

        NSRange prevRange=[chat.string rangeOfString:@"▸ Preview"];
        require(prevRange.location!=NSNotFound,"Preview link missing");
        [chat clickedOnLink:@"anees:file-preview" atIndex:prevRange.location];
        require([chat.string containsString:@"▾ Hide preview"] && [chat.string containsString:@"#include <iostream>"],"Preview expand");

        auto snap=[transcript snapshotWithPendingNotice:nil];
        auto payload=qwen_history::payload(@{@"turns":snap,@"tokens":[NSData data],@"think":@NO,@"budget":@2048});
        require(payload!=nil && [payload[@"turns"][0][@"exports"] count]==1,"History payload validation");
        [transcript restore:payload[@"turns"]];
        require(transcript.current.generatedFiles.count==1 && !transcript.current.generatedFiles.firstObject.path.length,"Restored lazy export");
        // Lazy re-materialization after restore.
        historyDirectory=tmpDir;
        require([self ensureGeneratedFile:transcript.current.generatedFiles.firstObject] &&
                [NSFileManager.defaultManager isReadableFileAtPath:transcript.current.generatedFiles.firstObject.path],
                "Lazy re-materialization");
        historyDirectory=nil;
        [self reset:nil];
    } @finally {
        historyDirectory=nil;
        [NSFileManager.defaultManager removeItemAtURL:tmpDir error:nil];
    }
    NSLog(@"Passed format generation (PDF, DOCX, DOC, XLSX, XLS, PPTX, CSV, HTML, RTF, MD, code), security, UI card and history checks");

    if(!live) return YES;
    NSURL *liveDir=testChatDirectory(NSUUID.UUID.UUIDString);
    @try {
        historyDirectory=liveDir;
        greedyForChecks=YES;
        [webMenu selectItemAtIndex:NSInteger(qweb::Mode::Offline)];
        input.string=@"Create a short PDF file about C++ variables with a 3-line code example.";
        [self submit:nil];
        double deadline=now()+240;
        while(running && now()<deadline)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.03]];
        auto reply=transcript.current;
        NSLog(@"Live export: %@ — files=%lu",status.stringValue,(unsigned long)reply.generatedFiles.count);
        require(!running && reply.generatedFiles.count>=1,"Live model did not produce a generated file");
        AneesGeneratedFile *pdf=reply.generatedFiles.firstObject;
        require([pdf.ext isEqual:@"pdf"] && pdf.path.length && pdf.byteSize>1000,"Live generated PDF missing");
        NSData *bytes=[NSData dataWithContentsOfFile:pdf.path];
        PDFDocument *doc=[[PDFDocument alloc] initWithData:bytes];
        require(doc && doc.pageCount>=1,"Live PDF unreadable");
        NSString *extracted=qfiles::docs::pdf(bytes,never);
        require([extracted localizedCaseInsensitiveContainsString:@"C++"] ||
                [extracted localizedCaseInsensitiveContainsString:@"int"],"Live PDF content");
        require(![reply.body localizedCaseInsensitiveContainsString:@"cannot generate a pdf"],"Model refused PDF");
        NSLog(@"Live PDF generated: %@ (%lu bytes, %lu pages)",pdf.name,(unsigned long)pdf.byteSize,(unsigned long)doc.pageCount);
        [self reset:nil];
    } @finally {
        history=nil;
        historyDirectory=nil;
        [NSFileManager.defaultManager removeItemAtURL:liveDir error:nil];
    }
    return YES;
}
@end
