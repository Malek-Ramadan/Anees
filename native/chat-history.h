#pragma once

// Keep all storage and transcript work on the main thread. Never inspect live
// engine buffers here. committedTokens is a copy of the last accepted turn.
static NSString *const QwenLastChat=@"QwenLastChat";
static NSString *historyTitle(NSString *text,NSUInteger limit) {
    NSString *plain=[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *title=[plain stringByReplacingOccurrencesOfString:@"\\s+" withString:@" "
                                    options:NSRegularExpressionSearch range:{0,plain.length}];
    if(!title.length) return @"Untitled chat";
    if(title.length<=limit) return title;
    NSRange prefix=[title rangeOfComposedCharacterSequencesForRange:NSMakeRange(0,limit-1)];
    return [[title substringWithRange:prefix] stringByAppendingString:@"…"];
}

@implementation LocalChat (ChatHistory)
- (void)historyError:(NSString *)message error:(NSError *)error {
    status.stringValue=message;
    status.toolTip=error.localizedDescription;
    NSBeep();
}
- (BOOL)connectHistory {
    if(history) return YES;
    if(!historyDirectory) return NO; // UI and generation tests never open real history.
    NSError *error=nil;
    history=[[QwenHistory alloc] initWithDirectory:historyDirectory error:&error];
    if(!history) [self historyError:@"History unavailable. Chats are unsaved." error:error];
    return history!=nil;
}
- (void)rememberCurrent {
    if(rememberSelection)
        [NSUserDefaults.standardUserDefaults setObject:chatID?:@"" forKey:QwenLastChat];
}
- (BOOL)saveIfNeeded {
    if(!historyDirty) return YES;
    if(![self connectHistory]) return NO;
    NSString *pending=running?@"Interrupted. This partial turn is excluded from the model’s context.":nil;
    NSArray<NSDictionary *> *turns=[transcript snapshotWithPendingNotice:pending];
    if(!turns.count) return NO;
    if(!chatID){
        chatID=NSUUID.UUID.UUIDString;
        chatTitle=historyTitle(turns.firstObject[@"prompt"],72);
    }
    NSMutableDictionary *record=[@{@"id":chatID,@"title":chatTitle,@"revision":@(chatRevision),
        @"turns":turns,@"tokens":committedTokens?:[NSData data],
        @"think":@(think.state==NSControlStateValueOn),@"budget":@(reasoningMenu.selectedTag)} mutableCopy];
    if(modelConfig.muse()) record[@"museFormat"]=@(modelConfig.formatName());
    if(modelConfig.gemma()) record[@"gemmaFormat"]=@(modelConfig.formatName());
    if(committedVisuals.count) record[@"visuals"]=committedVisuals;
    NSError *error=nil;
    BOOL ok=[history save:record error:&error];
    // Another app instance may have advanced the same conversation or
    // deleted it. Preserve the new work as a separate branch in that case.
    if(!ok && error.code==QwenHistoryConflict){
        record[@"id"]=NSUUID.UUID.UUIDString;
        record[@"title"]=historyTitle([historyTitle(chatTitle,80) stringByAppendingString:@" (copy)"],92);
        record[@"revision"]=@0;
        ok=[history save:record error:&error];
        if(ok){
            chatID=record[@"id"]; chatTitle=record[@"title"]; chatRevision=0;
            savedCopy=YES;
        }
    }
    if(!ok){
        [self historyError:@"Chat not saved. Check storage and try again." error:error];
        return NO;
    }
    ++chatRevision;
    historyDirty=NO;
    [self rememberCurrent];
    if(!running && savedCopy){
        status.stringValue=@"Chat changed in another window. Saved a separate copy.";
        savedCopy=NO;
    }
    return YES;
}
- (void)checkpoint:(BOOL)first {
    if(!historyDirectory) return;
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if(!first && now-lastCheckpoint<15) return;
    lastCheckpoint=now;
    historyDirty=YES;
    [self saveIfNeeded];
}
- (BOOL)readyToQuit {
    if([self saveIfNeeded]) return YES;
    NSAlert *alert=[NSAlert new];
    alert.messageText=@"Quit without saving the latest changes?";
    alert.informativeText=status.toolTip?:@"The latest changes could not be saved to chat history.";
    [alert addButtonWithTitle:@"Keep open"];
    [alert addButtonWithTitle:@"Quit without saving"];
    if([alert runModal]==NSAlertSecondButtonReturn) return YES;
    [window makeKeyAndOrderFront:nil];
    return NO;
}
- (void)displayRecord:(NSDictionary *)record {
    if(running) return;
    // Keep drafts in this window only. Never attach them to a different chat.
    if(input.string.length) drafts[chatID?:@""]=[input.string copy];
    else [drafts removeObjectForKey:chatID?:@""];
    if(pendingFiles.count) fileDrafts[chatID?:@""]=pendingFiles;
    else [fileDrafts removeObjectForKey:chatID?:@""];
    [input.undoManager removeAllActions];
    session.reset(); tokenizer.reset(); engine.reset();
    // Reopening a record restores its vocabulary. Within a family, honor
    // the user's active quantization and loading choices across conversations.
    NSString *museFormat=record[@"museFormat"];
    const auto family=record[@"gemmaFormat"]?ModelFamily::Gemma:museFormat?ModelFamily::Muse:ModelFamily::Qwen;
    if(record && family!=modelConfig.family){
        modelConfig=ModelConfig{};
        if(family==ModelFamily::Gemma) modelConfig=gemmaChoice();
        if(museFormat){
            modelConfig.family=ModelFamily::Muse;
            for(auto q:panelFormats){
                modelConfig.quant=q;
                if([museFormat isEqual:@(modelConfig.formatName())]) break;
            }
            if(access(modelConfig.museFile().file.path,F_OK)){
                for(auto q:panelFormats){
                    auto alternative=ModelConfig{q,LoadMode::Hybrid,ModelFamily::Muse};
                    if(!access(alternative.museFile().file.path,F_OK)){modelConfig=alternative; break;}
                }
            }
        }
        if(rememberSelection) saveModel(NSUserDefaults.standardUserDefaults,modelConfig);
        [self refreshModel];
    }
    chatID=record[@"id"]; chatTitle=record[@"title"];
    chatRevision=[record[@"revision"] integerValue];
    committedTokens=record[@"tokens"];
    committedVisuals=record[@"visuals"];
    historyDirty=savedCopy=NO;
    if(record){
        think.state=[record[@"think"] boolValue]?NSControlStateValueOn:NSControlStateValueOff;
        if(![reasoningMenu selectItemWithTag:[record[@"budget"] integerValue]])
            [reasoningMenu selectItemWithTag:ReplyBudget::defaultReasoning];
    }
    think.enabled=!committedTokens.length;
    [self updateThinkControls:nil];
    [self updateUsage:committedTokens.length/sizeof(int)];
    [transcript restore:record[@"turns"]];
    welcome.hidden=transcript.current!=nil;
    copy.title=transcript.current.onlyReasoning?@"Copy reasoning":@"Copy reply";
    copy.enabled=transcript.current.source.length>0;
    exportButton.enabled=copy.enabled;
    status.stringValue=record?[NSString stringWithFormat:@"Saved chat   ·   %@",chatTitle]:@"Chats saved on this Mac";
    status.toolTip=chatTitle;
    input.string=drafts[chatID?:@""]?:@"";
    pendingFiles=fileDrafts[chatID?:@""];
    [self refreshFiles];
    input.selectedRange=NSMakeRange(input.string.length,0);
    input.needsDisplay=YES;
    [self rememberCurrent];
    [window makeFirstResponder:input];
}
- (BOOL)openIdentifier:(NSString *)identifier {
    if(running || ![self saveIfNeeded] || ![self connectHistory]) return NO;
    NSError *error=nil;
    NSDictionary *record=[history load:identifier error:&error];
    if(!record){
        [self historyError:@"Could not reopen this chat. Check History." error:error];
        return NO;
    }
    if(![chatID isEqual:identifier] || chatRevision!=[record[@"revision"] integerValue])
        [self displayRecord:record];
    return YES;
}
- (void)restoreSelection:(NSString *)selected {
    if(selected.length) [self openIdentifier:selected];
    else if(!selected && [self connectHistory]){
        NSError *error=nil;
        NSArray *rows=[history list:&error];
        if(rows.count) [self openIdentifier:rows.firstObject[@"id"]];
        else if(!rows) [self historyError:@"Could not read chat history." error:error];
    }
}
- (BOOL)renameRecord:(NSDictionary *)row title:(NSString *)title {
    if(running || ![self saveIfNeeded]) return NO;
    NSError *error=nil;
    NSMutableDictionary *record=[[history load:row[@"id"] error:&error] mutableCopy];
    if(!record || ![record[@"revision"] isEqual:row[@"revision"]]){
        [self historyError:@"Chat changed. Reopen History and try again." error:error];
        return NO;
    }
    record[@"title"]=historyTitle(title,100);
    if(![history save:record error:&error]){
        [self historyError:@"Could not rename the chat." error:error];
        return NO;
    }
    if([chatID isEqual:record[@"id"]] && chatRevision==[record[@"revision"] integerValue]){
        chatTitle=record[@"title"]; ++chatRevision;
        status.stringValue=[NSString stringWithFormat:@"Saved chat   ·   %@",chatTitle];
        status.toolTip=chatTitle;
    }
    return YES;
}
- (BOOL)deleteRecord:(NSDictionary *)row {
    if(running || ![self saveIfNeeded]) return NO;
    NSError *error=nil;
    if(![history remove:row[@"id"] revision:[row[@"revision"] integerValue] error:&error]){
        [self historyError:@"Could not delete the chat. Reopen History and try again." error:error];
        return NO;
    }
    if([chatID isEqual:row[@"id"]]) [self displayRecord:nil];
    [drafts removeObjectForKey:row[@"id"]];
    [fileDrafts removeObjectForKey:row[@"id"]];
    return YES;
}
- (void)confirmRename:(NSDictionary *)row {
    [historyPopover close];
    NSAlert *alert=[NSAlert new];
    alert.messageText=@"Rename chat";
    NSTextField *field=[[NSTextField alloc] initWithFrame:NSMakeRect(0,0,300,24)];
    field.stringValue=row[@"title"];
    field.placeholderString=@"Chat title";
    alert.accessoryView=field;
    [alert addButtonWithTitle:@"Rename"];
    [alert addButtonWithTitle:@"Cancel"];
    alert.window.initialFirstResponder=field;
    [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse result){
        if(result==NSAlertFirstButtonReturn &&
           [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length)
            [self renameRecord:row title:field.stringValue];
    }];
}
- (void)confirmDelete:(NSDictionary *)row {
    [historyPopover close];
    NSAlert *alert=[NSAlert new];
    alert.messageText=@"Delete this chat?";
    alert.informativeText=[NSString stringWithFormat:@"“%@” and its saved messages will be removed from this Mac. This can’t be undone.",row[@"title"]];
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:@"Delete"].hasDestructiveAction=YES;
    [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse result){
        if(result==NSAlertSecondButtonReturn) [self deleteRecord:row];
    }];
}
- (void)showHistory:(id)sender {
    if(historyPopover.shown){[historyPopover close]; return;}
    if(running || ![self saveIfNeeded] || ![self connectHistory]) return;
    NSError *error=nil;
    NSArray *rows=[history list:&error];
    if(!rows){[self historyError:@"Could not read chat history." error:error]; return;}
    auto panel=[QwenHistoryPanel new];
    __weak LocalChat *owner=self;
    panel.openChat=^(NSDictionary *row){
        LocalChat *strong=owner;
        if(!strong) return;
        [strong->historyPopover close];
        [strong openIdentifier:row[@"id"]];
    };
    panel.renameChat=^(NSDictionary *row){[owner confirmRename:row];};
    panel.deleteChat=^(NSDictionary *row){[owner confirmDelete:row];};
    [panel showRows:rows current:chatID];
    historyPopover=[NSPopover new];
    historyPopover.behavior=NSPopoverBehaviorTransient;
    historyPopover.contentViewController=panel;
    [historyPopover showRelativeToRect:historyButton.bounds ofView:historyButton preferredEdge:NSRectEdgeMinY];
}
@end
