#pragma once
#import <Cocoa/Cocoa.h>

// The reader and the local chat lookup share one bundled set of sections.
@interface AneesWikiPanel : NSWindowController <NSOutlineViewDataSource,NSOutlineViewDelegate,NSSearchFieldDelegate>
- (void)showTopic:(NSString *)heading;
- (BOOL)checkReader;
@end

@implementation AneesWikiPanel {
    NSSearchField *_search;
    NSOutlineView *_tree;
    NSTextView *_article;
    NSTextField *_position;
    NSSegmentedControl *_step;
    NSArray<NSString *> *_chapters, *_terms;
    NSDictionary<NSString *,NSArray *> *_children;
    NSArray<NSDictionary *> *_matches;
    NSInteger _index;
}
- (instancetype)init {
    NSWindow *window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,960,620)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable|NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    if(!(self=[super initWithWindow:window])) return nil;
    window.title=@"Anees Wiki";
    window.contentMinSize=NSMakeSize(720,410);
    [window center];
    NSView *root=window.contentView;
    _search=[NSSearchField new];
    _search.placeholderString=@"Search the wiki";
    [_search setAccessibilityLabel:@"Search wiki titles and text"];
    _search.sendsSearchStringImmediately=YES;
    _search.delegate=self;

    _tree=[[NSOutlineView alloc] initWithFrame:NSMakeRect(0,0,300,520)];
    _tree.headerView=nil;
    _tree.style=NSTableViewStyleInset;
    _tree.backgroundColor=NSColor.clearColor;
    _tree.indentationPerLevel=12;
    _tree.columnAutoresizingStyle=NSTableViewLastColumnOnlyAutoresizingStyle;
    _tree.autoresizingMask=NSViewWidthSizable;
    _tree.allowsMultipleSelection=NO;
    [_tree setAccessibilityLabel:@"Wiki chapters and topics"];
    NSTableColumn *column=[[NSTableColumn alloc] initWithIdentifier:@"topic"];
    column.resizingMask=NSTableColumnAutoresizingMask;
    [_tree addTableColumn:column];
    _tree.outlineTableColumn=column;
    _tree.dataSource=self;
    _tree.delegate=self;
    auto sidebar=[NSScrollView new];
    sidebar.hasVerticalScroller=YES;
    sidebar.autohidesScrollers=YES;
    sidebar.drawsBackground=NO;
    sidebar.documentView=_tree;

    auto divider=[NSBox new];
    divider.boxType=NSBoxSeparator;
    auto reading=[NSTextView scrollableTextView];
    reading.hasVerticalScroller=YES;
    reading.autohidesScrollers=YES;
    _article=(NSTextView *)reading.documentView;
    (void)_article.layoutManager;
    _article.editable=NO;
    _article.selectable=YES;
    _article.textContainerInset=NSMakeSize(30,30);
    [_article setAccessibilityLabel:@"Wiki article"];

    _position=[NSTextField labelWithString:@""];
    _position.font=[NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    _position.textColor=NSColor.secondaryLabelColor;
    _step=[NSSegmentedControl segmentedControlWithImages:@[
        [NSImage imageWithSystemSymbolName:@"chevron.left" accessibilityDescription:@"Previous topic"],
        [NSImage imageWithSystemSymbolName:@"chevron.right" accessibilityDescription:@"Next topic"]]
        trackingMode:NSSegmentSwitchTrackingMomentary target:self action:@selector(step:)];
    [_step setToolTip:@"Previous topic" forSegment:0];
    [_step setToolTip:@"Next topic" forSegment:1];
    for(NSView *view in @[_search,sidebar,divider,reading,_position,_step]){
        view.translatesAutoresizingMaskIntoConstraints=NO;
        [root addSubview:view];
    }
    [NSLayoutConstraint activateConstraints:@[
        [_search.topAnchor constraintEqualToAnchor:root.topAnchor constant:16],
        [_search.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
        [_search.trailingAnchor constraintEqualToAnchor:divider.leadingAnchor constant:-16],
        [sidebar.topAnchor constraintEqualToAnchor:_search.bottomAnchor constant:10],
        [sidebar.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [sidebar.trailingAnchor constraintEqualToAnchor:divider.leadingAnchor],
        [sidebar.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-8],
        [divider.topAnchor constraintEqualToAnchor:root.topAnchor],
        [divider.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
        [divider.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:304],
        [divider.widthAnchor constraintEqualToConstant:1],
        [reading.leadingAnchor constraintEqualToAnchor:divider.trailingAnchor],
        [reading.topAnchor constraintEqualToAnchor:root.topAnchor],
        [reading.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [reading.bottomAnchor constraintEqualToAnchor:_step.topAnchor constant:-12],
        [_step.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
        [_step.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-20],
        [_position.leadingAnchor constraintEqualToAnchor:reading.leadingAnchor constant:32],
        [_position.centerYAnchor constraintEqualToAnchor:_step.centerYAnchor]
    ]];
    window.initialFirstResponder=_search;
    _search.nextKeyView=_tree;
    _tree.nextKeyView=_article;
    [root layoutSubtreeIfNeeded];
    return self;
}

// Chapter names are the top-level items. The leaves are section dictionaries.
- (NSInteger)outlineView:(NSOutlineView *)view numberOfChildrenOfItem:(id)item {
    return item?[_children[item] count]:_chapters.count;
}
- (id)outlineView:(NSOutlineView *)view child:(NSInteger)index ofItem:(id)item {
    return item?_children[item][index]:_chapters[index];
}
- (BOOL)outlineView:(NSOutlineView *)view isItemExpandable:(id)item {
    return [item isKindOfClass:NSString.class];
}
- (CGFloat)outlineView:(NSOutlineView *)view heightOfRowByItem:(id)item {
    NSString *title=[item isKindOfClass:NSString.class]?item:item[@"title"];
    return [title sizeWithAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:13]}].width>222?42:30;
}
- (NSView *)outlineView:(NSOutlineView *)view viewForTableColumn:(NSTableColumn *)column item:(id)item {
    BOOL chapter=[item isKindOfClass:NSString.class];
    NSString *key=chapter?@"chapter":@"topic";
    NSTableCellView *cell=[view makeViewWithIdentifier:key owner:self];
    if(!cell){
        cell=[NSTableCellView new];
        cell.identifier=key;
        auto field=[NSTextField wrappingLabelWithString:@""];
        field.font=[NSFont systemFontOfSize:13 weight:chapter?NSFontWeightSemibold:NSFontWeightRegular];
        field.maximumNumberOfLines=2;
        field.translatesAutoresizingMaskIntoConstraints=NO;
        [cell addSubview:field];
        cell.textField=field;
        [NSLayoutConstraint activateConstraints:@[
            [field.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:2],
            [field.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-3],
            [field.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]
        ]];
    }
    cell.textField.stringValue=chapter?item:item[@"title"];
    cell.toolTip=cell.textField.stringValue;
    return cell;
}

- (void)renderSection:(NSDictionary *)section {
    _index=section?(NSInteger)[_matches indexOfObjectIdenticalTo:section]:-1;
    BOOL valid=_index>=0 && _index<(NSInteger)_matches.count;
    [_step setEnabled:valid && _index>0 forSegment:0];
    [_step setEnabled:valid && _index+1<(NSInteger)_matches.count forSegment:1];
    _position.stringValue=valid?[NSString stringWithFormat:@"%@ %ld of %lu",_terms.count?@"Match":@"Topic",
        (long)_index+1,(unsigned long)_matches.count]:@"";
    auto content=[NSMutableAttributedString new];
    if(valid){
        [content appendAttributedString:markdown::text([section[@"page"] stringByAppendingString:@"\n"],
            [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],NSColor.controlAccentColor,markdown::paragraph(0,10))];
        [content appendAttributedString:markdown::text([section[@"title"] stringByAppendingString:@"\n"],
            [NSFont systemFontOfSize:25 weight:NSFontWeightBold],NSColor.labelColor,markdown::paragraph(0,18))];
        [content appendAttributedString:markdown::render(section[@"body"],false)];
        for(NSString *term in _terms){
            NSUInteger start=0;
            while(start<content.length){
                NSRange r=[content.string rangeOfString:term options:NSCaseInsensitiveSearch|NSDiacriticInsensitiveSearch
                    range:NSMakeRange(start,content.length-start)];
                if(r.location==NSNotFound || !r.length) break;
                [content addAttribute:NSBackgroundColorAttributeName value:[NSColor.systemYellowColor colorWithAlphaComponent:.32] range:r];
                start=NSMaxRange(r);
            }
        }
    }else{
        NSString *empty=_terms.count?@"## No matching topics\n\nTry fewer words or clear the search field.":
            @"## Wiki unavailable\n\nThis build is missing its local documentation.";
        [content appendAttributedString:markdown::render(empty,false)];
    }
    [_article.textStorage setAttributedString:content];
    [_article setSelectedRange:NSMakeRange(0,0)];
    [_article scrollPoint:NSZeroPoint];
}
- (void)outlineViewSelectionDidChange:(NSNotification *)note {
    if(_tree.selectedRow<0) return;
    id item=[_tree itemAtRow:_tree.selectedRow];
    if([item isKindOfClass:NSString.class]){
        [_tree expandItem:item];
        [self renderSection:_children[item].firstObject];
    }else if(item) [self renderSection:item];
}
- (void)selectSection:(NSDictionary *)section {
    if(!section){[self renderSection:nil]; return;}
    // NSOutlineView tracks item identity. JSON may create a fresh string for
    // the same chapter name in each section.
    NSUInteger page=[_chapters indexOfObject:section[@"page"]];
    if(page==NSNotFound) return;
    [_tree expandItem:_chapters[page]];
    NSInteger row=[_tree rowForItem:section];
    if(row<0) return;
    if(row==_tree.selectedRow) [self renderSection:section];
    else [_tree selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    [_tree scrollRowToVisible:row];
}
- (void)step:(NSSegmentedControl *)control {
    NSInteger next=_index+(control.selectedSegment?1:-1);
    if(next>=0 && next<(NSInteger)_matches.count) [self selectSection:_matches[next]];
}
- (void)filterForTopic:(NSString *)heading {
    auto words=[NSMutableOrderedSet<NSString *> new];
    for(NSString *word in [_search.stringValue componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet])
        if(word.length) [words addObject:word];
    _terms=words.array;
    auto groups=[NSMutableDictionary<NSString *,NSMutableArray *> new];
    auto pages=[NSMutableArray<NSString *> new];
    auto matches=[NSMutableArray<NSDictionary *> new];
    NSDictionary *preferred=nil;
    for(NSDictionary *row in qwiki::sections()){
        NSString *page=row[@"page"];
        if(_terms.count){
            NSString *text=[NSString stringWithFormat:@"%@\n%@\n%@",page,row[@"title"],row[@"body"]];
            BOOL found=YES;
            for(NSString *term in _terms) if(![text localizedStandardContainsString:term]){found=NO;break;}
            if(!found) continue;
        }
        if(!groups[page]){groups[page]=[NSMutableArray new]; [pages addObject:page];}
        [groups[page] addObject:row];
        [matches addObject:row];
        if([row[@"title"] isEqual:heading]) preferred=row;
    }
    [_tree deselectAll:nil];
    _children=groups;
    _chapters=pages;
    _matches=matches;
    [_tree reloadData];
    if(_terms.count) [_tree expandItem:nil expandChildren:YES];
    else [_tree collapseItem:nil collapseChildren:YES];
    if(heading.length && !preferred && !_terms.count){
        [self renderSection:nil];
        [_article.textStorage setAttributedString:markdown::render(
            @"## Topic unavailable\n\nThis saved reply refers to a topic that changed or moved. Search the current wiki to find its replacement.",false)];
    }else [self selectSection:preferred?:_matches.firstObject];
}
- (void)controlTextDidChange:(NSNotification *)note {
    NSString *current=_search.stringValue.length && _index>=0 && _index<(NSInteger)_matches.count?_matches[_index][@"title"]:nil;
    [self filterForTopic:current];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)action {
    if(_matches.count && (action==@selector(moveDown:) || action==@selector(insertNewline:))){
        [self.window makeFirstResponder:_tree];
        return YES;
    }
    return NO;
}
- (void)showTopic:(NSString *)heading {
    _search.stringValue=@"";
    [self filterForTopic:heading];
    [self showWindow:nil];
    [self.window makeFirstResponder:_search];
}

// Exercise the same lookup, navigation and Markdown rendering offscreen.
- (BOOL)checkReader {
    auto rows=qwiki::sections();
    if(rows.count<2 || self.window.visible) return NO;
    [self filterForTopic:@"A retired chapter title"];
    if(_index!=-1 || ![_article.string containsString:@"Topic unavailable"]) return NO;
    [self filterForTopic:rows.lastObject[@"title"]];
    if(_index!=(NSInteger)rows.count-1 || ![_article.string containsString:rows.lastObject[@"title"]]) return NO;
    NSString *body=markdown::render(rows.firstObject[@"body"],false).string;
    // Find a term in the article text so this test survives edits to examples.
    NSString *term=nil;
    for(NSString *word in [body componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet]){
        if(word.length>=5 && ![rows.firstObject[@"title"] localizedStandardContainsString:word] &&
           ![rows.firstObject[@"page"] localizedStandardContainsString:word]){term=word;break;}
    }
    if(!term) return NO;
    auto change=[NSNotification notificationWithName:NSControlTextDidChangeNotification object:_search];
    _search.stringValue=term.uppercaseString;
    [self controlTextDidChange:change];
    if(![_matches containsObject:rows.firstObject] || ![_article.string localizedStandardContainsString:term]) return NO;
    _search.stringValue=@"no-such-topic-73d8bfa9";
    [self controlTextDidChange:change];
    if(_matches.count || ![_article.string containsString:@"No matching topics"]) return NO;
    _search.stringValue=@"";
    [self filterForTopic:nil];
    if(_index!=0 || _matches.count!=rows.count || _tree.selectedRow<0 ||
       ![_article.string containsString:body]) return NO;
    NSView *root=self.window.contentView;
    root.wantsLayer=YES;
    root.layer.backgroundColor=NSColor.windowBackgroundColor.CGColor;
    [root layoutSubtreeIfNeeded];
    [_article.layoutManager ensureLayoutForTextContainer:_article.textContainer];
    [root displayIfNeeded];
    auto rep=[root bitmapImageRepForCachingDisplayInRect:root.bounds];
    [root cacheDisplayInRect:root.bounds toBitmapImageRep:rep];
    auto png=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return [png writeToFile:@"build-native/wiki.png" atomically:YES];
}
@end
