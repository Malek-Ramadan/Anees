#pragma once
#import <Cocoa/Cocoa.h>

// Navigation changes selection only. An explicit click or Return opens a chat.
@interface QwenHistoryTable : NSTableView
@end

@interface QwenHistoryPanel : NSViewController <NSTableViewDelegate,NSTableViewDataSource,NSSearchFieldDelegate>
@property(copy) void (^openChat)(NSDictionary *row);
@property(copy) void (^renameChat)(NSDictionary *row);
@property(copy) void (^deleteChat)(NSDictionary *row);
- (void)showRows:(NSArray<NSDictionary *> *)rows current:(NSString *)identifier;
@end

@implementation QwenHistoryTable
- (void)keyDown:(NSEvent *)event {
    NSString *key=event.charactersIgnoringModifiers;
    if(self.selectedRow>=0 && ([key isEqual:@"\r"] || [key isEqual:@"\x03"] || [key isEqual:@" "])) {
        [self sendAction:self.action to:self.target];
    } else if(self.selectedRow>=0 && key.length && [key characterAtIndex:0]==NSRightArrowFunctionKey) {
        NSTableCellView *cell=[self viewAtColumn:0 row:self.selectedRow makeIfNecessary:YES];
        [(NSButton *)[cell viewWithTag:2] performClick:nil];
    } else {
        [super keyDown:event];
    }
}
@end

@implementation QwenHistoryPanel {
    NSArray<NSDictionary *> *_rows, *_visible;
    NSString *_current;
    NSSearchField *_search;
    QwenHistoryTable *_table;
    NSScrollView *_scroll;
    NSStackView *_empty;
    NSTextField *_count, *_emptyTitle, *_emptyHint;
    NSDateFormatter *_date;
}
- (void)loadView {
    self.view=[[NSView alloc] initWithFrame:NSMakeRect(0,0,380,410)];
    self.preferredContentSize=self.view.frame.size;
    auto title=[NSTextField labelWithString:@"Chat history"];
    title.font=[NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
    _count=[NSTextField labelWithString:@""];
    _count.font=[NSFont systemFontOfSize:12];
    _count.textColor=NSColor.secondaryLabelColor;
    _search=[NSSearchField new];
    _search.placeholderString=@"Search titles";
    [_search setAccessibilityLabel:@"Search chat titles"];
    _search.delegate=self;
    _search.sendsSearchStringImmediately=YES;

    _table=[[QwenHistoryTable alloc] initWithFrame:NSMakeRect(0,0,372,310)];
    _table.style=NSTableViewStyleInset;
    _table.headerView=nil;
    _table.autoresizingMask=NSViewWidthSizable;
    _table.rowHeight=50;
    _table.intercellSpacing=NSMakeSize(0,3);
    _table.backgroundColor=NSColor.clearColor;
    _table.columnAutoresizingStyle=NSTableViewLastColumnOnlyAutoresizingStyle;
    _table.allowsEmptySelection=YES;
    auto column=[[NSTableColumn alloc] initWithIdentifier:@"chat"];
    column.resizingMask=NSTableColumnAutoresizingMask;
    [_table addTableColumn:column];
    _table.delegate=self;
    _table.dataSource=self;
    _table.target=self;
    _table.action=@selector(openRow:);
    [_table setAccessibilityLabel:@"Saved chats"];
    _table.toolTip=@"Return opens the selected chat. Right Arrow shows its actions.";
    _scroll=[NSScrollView new];
    _scroll.drawsBackground=NO;
    _scroll.hasVerticalScroller=YES;
    _scroll.autohidesScrollers=YES;
    _scroll.documentView=_table;
    _search.nextKeyView=_table;

    auto icon=[NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"clock.arrow.circlepath" accessibilityDescription:nil]];
    icon.symbolConfiguration=[NSImageSymbolConfiguration configurationWithPointSize:30 weight:NSFontWeightRegular];
    icon.contentTintColor=NSColor.secondaryLabelColor;
    _emptyTitle=[NSTextField labelWithString:@""];
    _emptyTitle.font=[NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    _emptyHint=[NSTextField labelWithString:@""];
    _emptyHint.textColor=NSColor.secondaryLabelColor;
    _empty=[NSStackView stackViewWithViews:@[icon,_emptyTitle,_emptyHint]];
    _empty.orientation=NSUserInterfaceLayoutOrientationVertical;
    _empty.alignment=NSLayoutAttributeCenterX;
    _empty.spacing=7;
    for(NSView *v in @[title,_count,_search,_scroll,_empty]) {
        v.translatesAutoresizingMaskIntoConstraints=NO;
        [self.view addSubview:v];
    }
    [NSLayoutConstraint activateConstraints:@[
        [title.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:17],
        [title.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:15],
        [_count.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-18],
        [_count.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
        [_search.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:12],
        [_search.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:15],
        [_search.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-15],
        [_scroll.topAnchor constraintEqualToAnchor:_search.bottomAnchor constant:9],
        [_scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:4],
        [_scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-4],
        [_scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-7],
        [_empty.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_empty.centerYAnchor constraintEqualToAnchor:_scroll.centerYAnchor constant:-15],
    ]];
    _date=[NSDateFormatter new];
    _date.dateStyle=NSDateFormatterShortStyle;
    _date.timeStyle=NSDateFormatterShortStyle;
    _date.doesRelativeDateFormatting=YES;
}
- (void)viewDidAppear {
    [super viewDidAppear];
    [self.view.window makeFirstResponder:_search];
}
- (void)showRows:(NSArray<NSDictionary *> *)rows current:(NSString *)identifier {
    (void)self.view;
    _rows=[rows copy];
    _current=[identifier copy];
    _search.stringValue=@"";
    [self filterRows];
}
- (void)controlTextDidChange:(NSNotification *)note { [self filterRows]; }
- (void)filterRows {
    NSString *query=[_search.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _visible=query.length?[_rows filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *row, NSDictionary *bindings){
        (void)bindings;
        return [row[@"title"] localizedStandardContainsString:query];
    }]]:_rows;
    _empty.hidden=_visible.count>0;
    _scroll.hidden=!_empty.hidden;
    _emptyTitle.stringValue=_rows.count?@"No matching chats":@"No chats yet";
    _emptyHint.stringValue=_rows.count?@"Try a different title.":@"Your conversations will appear here.";
    _count.stringValue=_rows.count?[NSString localizedStringWithFormat:
        (_visible.count==1?@"%lu chat":@"%lu chats"),(unsigned long)_visible.count]:@"";
    [_table deselectAll:nil];
    [_table reloadData];
    if(_visible.count) [_table scrollRowToVisible:0];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)sel {
    if(!_visible.count) return NO;
    if(sel==@selector(moveDown:) || sel==@selector(insertNewline:)) {
        [self.view.window makeFirstResponder:_table];
        [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        [_table scrollRowToVisible:0];
        if(sel==@selector(insertNewline:)) [self openRow:_table];
        return YES;
    }
    return NO;
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView { return _visible.count; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)index {
    NSTableCellView *cell=[table makeViewWithIdentifier:column.identifier owner:self];
    if(!cell) {
        cell=[[NSTableCellView alloc] initWithFrame:NSMakeRect(0,0,350,50)];
        cell.identifier=column.identifier;
        auto marker=[[NSImageView alloc] initWithFrame:NSMakeRect(6,15,20,20)];
        [cell addSubview:marker];
        cell.imageView=marker;
        for(int line=0;line<2;++line) {
            auto field=[NSTextField labelWithString:@""];
            field.frame=NSMakeRect(34,line?6:25,277,18);
            field.autoresizingMask=NSViewWidthSizable;
            field.lineBreakMode=NSLineBreakByTruncatingTail;
            field.font=[NSFont systemFontOfSize:line?12:13 weight:line?NSFontWeightRegular:NSFontWeightMedium];
            if(line) { field.textColor=NSColor.secondaryLabelColor; field.tag=1; }
            else cell.textField=field;
            [cell addSubview:field];
        }
        auto menu=[NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"ellipsis.circle" accessibilityDescription:@"Chat actions"]
            target:self action:@selector(actions:)];
        menu.frame=NSMakeRect(316,10,30,30);
        menu.bordered=NO;
        menu.tag=2;
        menu.autoresizingMask=NSViewMinXMargin;
        menu.contentTintColor=NSColor.secondaryLabelColor;
        [cell addSubview:menu];
    }
    NSDictionary *row=_visible[index];
    BOOL active=[_current isEqual:row[@"id"]];
    NSString *title=row[@"title"];
    cell.objectValue=row;
    cell.textField.stringValue=title;
    cell.textField.toolTip=title;
    cell.imageView.image=[NSImage imageWithSystemSymbolName:active?@"checkmark.circle.fill":@"bubble.left"
                                accessibilityDescription:active?@"Current chat":nil];
    cell.imageView.contentTintColor=active?NSColor.controlAccentColor:NSColor.secondaryLabelColor;
    NSUInteger turns=[row[@"count"] unsignedIntegerValue];
    NSString *detail=[NSString localizedStringWithFormat:turns==1?@"%@  ·  %lu turn":@"%@  ·  %lu turns",
        [_date stringFromDate:row[@"updated"]],(unsigned long)turns];
    [(NSTextField *)[cell viewWithTag:1] setStringValue:detail];
    auto menu=(NSButton *)[cell viewWithTag:2];
    menu.toolTip=[@"Actions for " stringByAppendingString:title];
    [menu setAccessibilityLabel:menu.toolTip];
    return cell;
}
- (void)openRow:(id)sender {
    NSInteger index=_table.selectedRow;
    if(index>=0 && index<(NSInteger)_visible.count && self.openChat) self.openChat(_visible[index]);
}
- (void)actions:(NSButton *)button {
    NSInteger index=[_table rowForView:button];
    if(index<0 || index>=(NSInteger)_visible.count) return;
    NSMenu *menu=[NSMenu new];
    auto rename=[menu addItemWithTitle:@"Rename…" action:@selector(renameRow:) keyEquivalent:@""];
    rename.image=[NSImage imageWithSystemSymbolName:@"pencil" accessibilityDescription:nil];
    auto remove=[menu addItemWithTitle:@"Delete…" action:@selector(deleteRow:) keyEquivalent:@""];
    remove.image=[NSImage imageWithSystemSymbolName:@"trash" accessibilityDescription:nil];
    for(NSMenuItem *item in @[rename,remove]) {
        item.target=self;
        item.representedObject=_visible[index];
    }
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,NSHeight(button.bounds)) inView:button];
}
- (void)renameRow:(NSMenuItem *)item { if(self.renameChat) self.renameChat(item.representedObject); }
- (void)deleteRow:(NSMenuItem *)item { if(self.deleteChat) self.deleteChat(item.representedObject); }
@end
