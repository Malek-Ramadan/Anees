#pragma once
#import <Cocoa/Cocoa.h>

// Foundation parses CommonMark and tables into semantic ranges. Build new
// AppKit attributes for those ranges. Don't pass through attachments, image
// URLs, HTML or arbitrary link schemes from generated text.
namespace markdown {
using Rich = NSMutableAttributedString;
using Style = NSMutableParagraphStyle;
using Intent = NSPresentationIntent;
static NSString *const codeSource=@"QwenCodeSource";

static Style *paragraph(CGFloat before=0,CGFloat after=10){
    Style *p=[Style new];
    p.baseWritingDirection=NSWritingDirectionNatural;
    p.lineSpacing=3.5;
    p.paragraphSpacingBefore=before;
    p.paragraphSpacing=after;
    return p;
}
static NSAttributedString *text(NSString *s,NSFont *font,NSColor *ink,NSParagraphStyle *p){
    return [[NSAttributedString alloc] initWithString:s attributes:@{
        NSFontAttributeName:font,NSForegroundColorAttributeName:ink,NSParagraphStyleAttributeName:p}];
}
static NSAttributedString *label(NSString *s,NSColor *ink,CGFloat before=0){
    return text([s stringByAppendingString:@"\n"],[NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],
                ink,paragraph(before,5));
}
static NSTextTable *table(NSInteger columns){
    auto t=[NSTextTable new];
    t.numberOfColumns=columns;
    t.collapsesBorders=YES;
    [t setWidth:9 type:NSTextBlockValueTypeAbsolute forLayer:NSTextBlockLayerMargin edge:NSMaxYEdge];
    [t setContentWidth:100 type:NSTextBlockValueTypePercentage];
    return t;
}
static NSTextTableBlock *cell(NSTextTable *t,NSInteger row,NSInteger col,NSColor *fill,CGFloat padding){
    auto block=[[NSTextTableBlock alloc] initWithTable:t startingRow:row rowSpan:1 startingColumn:col columnSpan:1];
    block.backgroundColor=fill;
    [block setWidth:padding type:NSTextBlockValueTypeAbsolute forLayer:NSTextBlockLayerPadding];
    return block;
}
static Style *panel(NSColor *fill,CGFloat padding){
    auto box=cell(table(1),0,0,fill,padding);
    auto p=paragraph(0,0);
    p.textBlocks=@[box];
    return p;
}
static NSAttributedString *prompt(NSString *s){
    auto p=panel([NSColor.systemBlueColor colorWithAlphaComponent:.065],11);
    return text([s stringByAppendingString:@"\n"],[NSFont systemFontOfSize:15],NSColor.labelColor,p);
}

static void inlines(Rich *out,NSAttributedString *doc,NSRange range,Style *p,CGFloat size,
                    bool bold,NSColor *ink){
    [doc enumerateAttributesInRange:range options:0 usingBlock:^(NSDictionary *a,NSRange r,BOOL *){
        NSUInteger flags=[a[NSInlinePresentationIntentAttributeName] unsignedIntegerValue];
        bool strong=bold || (flags&NSInlinePresentationIntentStronglyEmphasized);
        bool code=flags&NSInlinePresentationIntentCode;
        auto weight=strong?NSFontWeightSemibold:NSFontWeightRegular;
        auto font=code?[NSFont monospacedSystemFontOfSize:size*.89 weight:weight]:
                       [NSFont systemFontOfSize:size weight:weight];
        if(flags&NSInlinePresentationIntentEmphasized)
            font=[NSFontManager.sharedFontManager convertFont:font toHaveTrait:NSItalicFontMask];
        NSMutableDictionary *attrs=[@{NSFontAttributeName:font,NSForegroundColorAttributeName:ink,
                      NSParagraphStyleAttributeName:p} mutableCopy];
        if(code){
            attrs[NSBackgroundColorAttributeName]=[NSColor.labelColor colorWithAlphaComponent:.075];
            attrs[NSForegroundColorAttributeName]=NSColor.systemIndigoColor;
        }
        if(flags&NSInlinePresentationIntentStrikethrough) attrs[NSStrikethroughStyleAttributeName]=@1;
        NSURL *link=a[NSLinkAttributeName];
        if([link isKindOfClass:NSURL.class] && link.host.length &&
           ([link.scheme.lowercaseString isEqual:@"https"] || [link.scheme.lowercaseString isEqual:@"http"] )){
            attrs[NSLinkAttributeName]=link;
            attrs[NSToolTipAttributeName]=link.absoluteString;
        }
        NSString *value=[doc.string substringWithRange:r];
        if(flags&NSInlinePresentationIntentSoftBreak) value=@"\u2028";
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:value attributes:attrs]];
    }];
}
static void newline(Rich *out,Style *p,CGFloat size){
    [out appendAttributedString:text(@"\n",[NSFont systemFontOfSize:size],NSColor.labelColor,p)];
}
static void codeBlock(Rich *out,NSString *code,NSString *language,bool interactive){
    auto style=panel([NSColor.labelColor colorWithAlphaComponent:.052],12);
    style.baseWritingDirection=NSWritingDirectionLeftToRight;
    style.lineSpacing=2;
    style.lineBreakMode=NSLineBreakByCharWrapping;
    if(interactive){
        NSString *lang=[language componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet].firstObject;
        NSString *title=lang.length && lang.length<36 ? lang : @"Code";
        Rich *header=[text([title stringByAppendingString:@"     Copy code\n"],
                          [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold],
                          NSColor.secondaryLabelColor,style) mutableCopy];
        [header addAttributes:@{NSLinkAttributeName:@"qwen:copy",codeSource:code}
                        range:NSMakeRange(title.length+5,9)];
        [out appendAttributedString:header];
    }
    if(![code hasSuffix:@"\n"]) code=[code stringByAppendingString:@"\n"];
    [out appendAttributedString:text(code,[NSFont monospacedSystemFontOfSize:13.5 weight:NSFontWeightRegular],
                                    NSColor.labelColor,style)];
}

// Foundation omits empty Markdown cells. Fill the missing positions so the
// following text retains its correct column even while the table is streaming.
struct Grid {
    NSTextTable *view=nil;
    Intent *intent=nil;
    NSInteger index=0;
    void write(Rich *out,NSAttributedString *doc,NSRange r){
        NSInteger col=index%view.numberOfColumns,row=index/view.numberOfColumns;
        auto fill=row==0 ? [NSColor.systemBlueColor colorWithAlphaComponent:.09] :
                           [NSColor.labelColor colorWithAlphaComponent:(row%2?0:.025)];
        auto b=cell(view,row,col,fill,7);
        [b setWidth:.5 type:NSTextBlockValueTypeAbsolute forLayer:NSTextBlockLayerBorder];
        [b setBorderColor:NSColor.separatorColor];
        auto p=paragraph(0,0);
        p.textBlocks=@[b];
        auto align=intent.columnAlignments[col].integerValue;
        if(align==NSPresentationIntentTableColumnAlignmentRight) p.alignment=NSTextAlignmentRight;
        if(align==NSPresentationIntentTableColumnAlignmentCenter) p.alignment=NSTextAlignmentCenter;
        if(r.length) inlines(out,doc,r,p,14,row==0,NSColor.labelColor);
        newline(out,p,14);
        ++index;
    }
    void finish(Rich *out){
        if(!view) return;
        while(index%view.numberOfColumns) write(out,nil,{0,0});
        view=nil;
        intent=nil;
        index=0;
    }
    void append(Rich *out,NSAttributedString *doc,Intent *item,NSRange r){
        auto row=item.parentIntent;
        auto owner=row.parentIntent;
        if(!view || intent.identity!=owner.identity){
            finish(out);
            intent=owner;
            view=table(owner.columnCount);
        }
        while(index<row.row*view.numberOfColumns+item.column) write(out,nil,{0,0});
        write(out,doc,r);
    }
};

static NSAttributedString *render(NSString *source,bool interactive=true){
    if(!source.length) return [NSAttributedString new];
    auto doc=[[NSAttributedString alloc] initWithMarkdownString:source options:nil baseURL:nil error:nil];
    if(!doc.length){
        if(![source stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length)
            return [NSAttributedString new];
        return text([source stringByAppendingString:@"\n"],[NSFont systemFontOfSize:15.5],NSColor.labelColor,paragraph());
    }
    auto out=[Rich new];
    Grid grid;
    auto seenItems=[NSMutableIndexSet indexSet];
    NSRange r={0,0};
    for(NSUInteger start=0;start<doc.length;start=NSMaxRange(r)){
        Intent *block=[doc attribute:NSPresentationIntentAttributeName atIndex:start
               longestEffectiveRange:&r inRange:NSMakeRange(start,doc.length-start)];
        auto kind=block.intentKind;
        if(kind==NSPresentationIntentKindTableCell){
            grid.append(out,doc,block,r);
            continue;
        }
        grid.finish(out);
        if(kind==NSPresentationIntentKindCodeBlock){
            codeBlock(out,[doc.string substringWithRange:r],block.languageHint,interactive);
            continue;
        }
        if(kind==NSPresentationIntentKindThematicBreak){
            auto p=paragraph(2,9);
            p.alignment=NSTextAlignmentCenter;
            [out appendAttributedString:text(@"━━━━━━━━━━━━\n",[NSFont systemFontOfSize:11],NSColor.separatorColor,p)];
            continue;
        }
        Intent *item=nil;
        unsigned depth=0;
        bool quote=false;
        for(Intent *parent=block.parentIntent;parent;parent=parent.parentIntent){
            if(parent.intentKind==NSPresentationIntentKindListItem){
                if(!item) item=parent;
                depth++;
            }
            if(parent.intentKind==NSPresentationIntentKindBlockQuote) quote=true;
        }
        NSRange span;
        auto flags=[[doc attribute:NSInlinePresentationIntentAttributeName atIndex:start
                        longestEffectiveRange:&span inRange:r] unsignedIntegerValue];
        // Many Qwen replies use a standalone bold line for a section name.
        bool section=!item && !quote && r.length<=110 && span.length==r.length &&
                     (flags&NSInlinePresentationIntentStronglyEmphasized);
        bool heading=kind==NSPresentationIntentKindHeader || section;
        CGFloat size=heading?(block.headerLevel==1?23:block.headerLevel==2?20:17.5):15.5;
        auto p=paragraph(heading && out.length?7:0,heading?7:item?5:10);
        if(quote){
            p=panel([NSColor.systemBlueColor colorWithAlphaComponent:.05],9);
            [p.textBlocks.firstObject setWidth:3 type:NSTextBlockValueTypeAbsolute
                                      forLayer:NSTextBlockLayerBorder edge:NSMinXEdge];
            [p.textBlocks.firstObject setBorderColor:NSColor.systemBlueColor];
        }
        if(item){
            bool ordered=item.parentIntent.intentKind==NSPresentationIntentKindOrderedList;
            NSString *mark=ordered?[NSString stringWithFormat:@"%ld.",(long)item.ordinal]:(depth==1?@"•":@"◦");
            CGFloat left=6+MIN(depth-1,8u)*21;
            p.headIndent=left+(ordered?MAX(23,mark.length*9+7):18);
            p.firstLineHeadIndent=p.headIndent;
            if(![seenItems containsIndex:item.identity]){
                [seenItems addIndex:item.identity];
                p.firstLineHeadIndent=left;
                p.tabStops=@[[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:p.headIndent options:@{}]];
                [out appendAttributedString:text([mark stringByAppendingString:@"\t"],
                    [NSFont systemFontOfSize:ordered?14:16 weight:NSFontWeightSemibold],NSColor.systemBlueColor,p)];
            }
        }
        inlines(out,doc,r,p,size,heading,NSColor.labelColor);
        newline(out,p,size);
    }
    grid.finish(out);
    return out;
}

// Plain-text paste targets should get code and table contents without UI
// actions or Markdown punctuation. Rich paste targets also receive RTF.
static NSString *plain(NSAttributedString *formatted){
    NSMutableString *s=[formatted.string mutableCopy];
    [formatted enumerateAttribute:NSParagraphStyleAttributeName inRange:{0,formatted.length} options:0
        usingBlock:^(NSParagraphStyle *p,NSRange r,BOOL *){
            auto b=(NSTextTableBlock *)p.textBlocks.firstObject;
            if([b isKindOfClass:NSTextTableBlock.class] && b.startingColumn>0 && r.location>0 &&
               [s characterAtIndex:r.location-1]=='\n')
                [s replaceCharactersInRange:{r.location-1,1} withString:@"\t"];
        }];
    [s replaceOccurrencesOfString:@"\u2028" withString:@"\n" options:0 range:{0,s.length}];
    if([s hasSuffix:@"\n"]) [s deleteCharactersInRange:{s.length-1,1}];
    return s;
}
}
