// Standalone Foundation + SQLite tests. All files are under a fresh temp folder.
#include "history.h"
#include <iostream>
#include <stdexcept>
#include <vector>

static void check(bool ok,const char *what,NSError *error=nil) {
    if(!ok) throw std::runtime_error(std::string(what)+(error?" — "+std::string(error.localizedDescription.UTF8String):""));
}
static QwenHistory *openStore(NSURL *dir) {
    NSError *error=nil;
    auto store=[[QwenHistory alloc] initWithDirectory:dir error:&error];
    check(store,"Open history",error);
    return store;
}
static void expectSave(QwenHistory *store,NSDictionary *record) {
    NSError *error=nil;
    BOOL saved=[store save:record error:&error];
    check(saved,"Save history",error);
}
static void checkMode(NSURL *url,mode_t mode) {
    struct stat st;
    check(!lstat(url.fileSystemRepresentation,&st) && (st.st_mode&07777)==mode,"Unexpected file permissions");
}
static void overwrite(NSURL *file,const char *sql,NSData *data=nil) {
    sqlite3 *db=nullptr;
    check(sqlite3_open_v2(file.fileSystemRepresentation,&db,SQLITE_OPEN_READWRITE,nullptr)==SQLITE_OK,
          "Opening temporary fixture database");
    sqlite3_stmt *q=nullptr;
    bool ok=sqlite3_prepare_v2(db,sql,-1,&q,nullptr)==SQLITE_OK &&
            (!data || sqlite3_bind_blob64(q,1,data.bytes,data.length,SQLITE_TRANSIENT)==SQLITE_OK) &&
            sqlite3_step(q)==SQLITE_DONE;
    sqlite3_finalize(q);
    sqlite3_close(db);
    check(ok,"Writing a damaged fixture");
}

static void testVisualLimits(NSDictionary *base) {
    // Share the synthetic features across repeated images so the test stays small.
    std::vector<int> tokens;
    NSMutableArray *items=[NSMutableArray new];
    auto image=[&](NSUInteger edge,NSData *features){
        tokens.push_back(248053);
        [items addObject:@{@"start":@(tokens.size()),@"cols":@(edge),@"rows":@(edge),@"data":features}];
        tokens.insert(tokens.end(),edge*edge,248056);
        tokens.push_back(248054);
    };
    auto features=[](NSUInteger edge){return [[NSMutableData dataWithLength:edge*edge*2048*sizeof(float)] copy];};
    auto validate=[&](){
        NSMutableDictionary *record=[base mutableCopy];
        record[@"tokens"]=[NSData dataWithBytes:tokens.data() length:tokens.size()*sizeof(int)];
        record[@"visuals"]=items;
        return qwen_history::payload(record)!=nil;
    };
    image(13,features(13));
    check(!validate(),"Accepted an image larger than 144 pads");
    tokens.clear();
    [items removeAllObjects];
    NSData *large=features(12);
    for(int i=0;i<28;++i) image(12,large);
    image(8,features(8));
    check(validate(),"Rejected 4096 visual pads");
    image(1,features(1));
    check(!validate(),"Accepted more than 4096 visual pads");
}

static void test(NSURL *dir) {
    NSURL *file=[dir URLByAppendingPathComponent:@"history.sqlite3"];
    auto first=openStore(dir);
    checkMode(dir,0700);
    checkMode(file,0600);
    check([[first list:nil] isEqual:@[]],"New history is not empty");
    NSString *a=NSUUID.UUID.UUIDString,*b=NSUUID.UUID.UUIDString;
    NSDictionary *turn=@{@"prompt":@"أين؟ 🌍",@"body":@"**Paris** [1]\n",@"thought":@"a\nb",@"notice":@"",
        @"spoken":@"[00:02] مرحباً بالعالم",@"webInfo":@"Web search  ·  1 source",
        @"sources":@[@{@"title":@"Example",@"url":@"https://example.org/",@"kind":@"Page"}],
        @"exports":@[@{@"name":@"Guide.pdf",@"ext":@"pdf",@"fromTag":@YES,@"byteSize":@4096}]};
    NSDictionary *stopped=@{@"prompt":@"Continue",@"body":@"",@"thought":@"",@"notice":@"Stopped"};
    int ids[]={0,248068,248069,248319,17};
    NSData *tokens=[NSData dataWithBytes:ids length:sizeof(ids)];
    NSDictionary *chat=@{@"id":a,@"title":@"Chat '🌍'\nA",@"revision":@0,@"tokens":tokens,
                         @"turns":@[turn,stopped],@"think":@YES,@"budget":@2048};
    NSDictionary *empty=@{@"id":b,@"title":@"Interrupted",@"revision":@0,@"tokens":[NSData data],
                          @"turns":@[stopped],@"think":@NO,@"budget":@0};
    expectSave(first,chat);
    first=nil;
    check(!chmod(dir.fileSystemRepresentation,0755) && !chmod(file.fileSystemRepresentation,0644),
          "Changing temporary fixture permissions");
    first=openStore(dir);
    checkMode(dir,0700);
    checkMode(file,0600);
    auto second=openStore(dir);
    auto stale=[second load:a error:nil];
    check(!stale[@"visuals"],"Legacy chat acquired visual data");
    for(NSString *key in @[@"id",@"title",@"tokens",@"turns",@"think",@"budget"])
        check([stale[key] isEqual:chat[key]],"Round trip changed a field");
    check([stale[@"revision"] isEqual:@1] && [chat[@"revision"] isEqual:@0],"Incorrect insert revision");
    NSError *error=nil;
    check(![second save:chat error:&error] && error.code==QwenHistoryConflict,"Duplicate ID overwrote chat");
    expectSave(second,empty);
    check([[[first load:b error:nil] objectForKey:@"tokens"] isEqual:[NSData data]],"Missing empty context");
    auto rows=[first list:nil];
    check(rows.count==2 && [rows.firstObject[@"id"] isEqual:b] && [rows.lastObject[@"count"] isEqual:@2] &&
          [rows.firstObject[@"updated"] isKindOfClass:NSDate.class] && rows.lastObject.count==5,
          "Incorrect summary order, type or turn count");
    NSMutableDictionary *edit=[stale mutableCopy];
    edit[@"title"]=@"Edited";
    edit[@"tokens"]=[NSMutableData dataWithLength:32768*4];
    expectSave(first,edit);
    auto saved=[second load:a error:nil];
    check([saved[@"tokens"] isEqual:edit[@"tokens"]] && [saved[@"revision"] isEqual:@2] &&
          [[second list:nil].firstObject[@"id"] isEqual:a],"Updated chat did not move to front");
    error=nil;
    check(![second save:stale error:&error] && error.code==QwenHistoryConflict,"Stale update succeeded");
    error=nil;
    check(![second remove:a revision:1 error:&error] && error.code==QwenHistoryConflict,"Stale delete succeeded");
    check([[first load:a error:nil] isEqual:saved],"Conflict changed winning edit");
    check([first remove:a revision:2 error:nil],"Current delete failed");
    error=nil;
    check(![second save:saved error:&error] && error.code==QwenHistoryConflict,"Update resurrected deleted chat");
    error=nil;
    check(![second remove:a revision:2 error:&error] && error.code==QwenHistoryConflict,"Repeated delete succeeded");
    error=nil;
    check(![second load:a error:&error] && error.code==QwenHistoryConflict,"Missing chat loaded");

    int visualIds[]={77,248053,248056,248056,248054,248053,248056,248054};
    NSData *visualTokens=[NSData dataWithBytes:visualIds length:sizeof(visualIds)];
    NSMutableData *pair=[NSMutableData dataWithLength:2*2048*sizeof(float)];
    float feature=-1.25f;
    [pair replaceBytesInRange:{pair.length-sizeof(float),sizeof(float)} withBytes:&feature];
    NSData *single=[NSMutableData dataWithLength:2048*sizeof(float)];
    NSDictionary *one=@{@"start":@2,@"cols":@2,@"rows":@1,@"data":pair};
    NSDictionary *two=@{@"start":@6,@"cols":@1,@"rows":@1,@"data":single};
    NSMutableDictionary *illustrated=[chat mutableCopy];
    illustrated[@"tokens"]=visualTokens;
    illustrated[@"visuals"]=@[one,two];
    expectSave(first,illustrated);
    auto loaded=[second load:a error:nil];
    check([loaded[@"visuals"] isEqual:illustrated[@"visuals"]] && [loaded[@"tokens"] isEqual:visualTokens],
          "Visual features or token offsets changed");
    check([second remove:a revision:1 error:nil],"Could not remove visual record");
    testVisualLimits(empty);
    NSMutableDictionary *muse=[empty mutableCopy];
    muse[@"id"]=NSUUID.UUID.UUIDString;
    muse[@"museFormat"]=@"IQ2_XS";
    int museIDs[]={200000,200022,200023,202047};
    muse[@"tokens"]=[NSData dataWithBytes:museIDs length:sizeof(museIDs)];
    expectSave(first,muse);
    auto reopened=[second load:muse[@"id"] error:nil];
    check([reopened[@"museFormat"] isEqual:muse[@"museFormat"]] &&
          [reopened[@"tokens"] isEqual:muse[@"tokens"]],"Lost Muse model or tokens");
    check([first remove:muse[@"id"] revision:1 error:nil],"Removing test Muse record");
    muse[@"visuals"]=@[];
    check(!qwen_history::payload(muse),"Accepted Muse visual features");
    [muse removeObjectForKey:@"visuals"];
    museIDs[3]=202048;
    muse[@"tokens"]=[NSData dataWithBytes:museIDs length:sizeof(museIDs)];
    check(!qwen_history::payload(muse),"Accepted invalid Muse token");
    muse[@"tokens"]=tokens;
    check(!qwen_history::payload(muse),"Accepted Qwen tokens for Muse");
    NSMutableDictionary *gemma=[empty mutableCopy];
    gemma[@"id"]=NSUUID.UUID.UUIDString;
    gemma[@"gemmaFormat"]=@"QAT Q4_K_XL";
    int gemmaIDs[]={2,105,106,262143};
    gemma[@"tokens"]=[NSData dataWithBytes:gemmaIDs length:sizeof(gemmaIDs)];
    expectSave(first,gemma);
    auto resumed=[second load:gemma[@"id"] error:nil];
    check([resumed[@"gemmaFormat"] isEqual:gemma[@"gemmaFormat"]] && !resumed[@"museFormat"] &&
          [resumed[@"tokens"] isEqual:gemma[@"tokens"]],"Lost Gemma model or tokens");
    check([first remove:gemma[@"id"] revision:1 error:nil],"Removing test Gemma record");
    gemma[@"museFormat"]=@"IQ2_XS";
    check(!qwen_history::payload(gemma),"Accepted two model families");
    [gemma removeObjectForKey:@"museFormat"];
    gemma[@"visuals"]=@[];
    check(!qwen_history::payload(gemma),"Accepted Gemma visual features");
    [gemma removeObjectForKey:@"visuals"];
    gemmaIDs[3]=262144;
    gemma[@"tokens"]=[NSData dataWithBytes:gemmaIDs length:sizeof(gemmaIDs)];
    check(!qwen_history::payload(gemma),"Accepted invalid Gemma token");
    gemma[@"tokens"]=tokens;
    check(!qwen_history::payload(gemma),"Accepted Qwen tokens for Gemma");

    // Bypass save to exercise defensive validation on reads as well as writes.
    int negative=-1,invalid=248320;
    auto valid=[first load:b error:nil];
    NSMutableDictionary *badLink=[turn mutableCopy];
    badLink[@"sources"]=@[@{@"title":@"Local file",@"url":@"file:///tmp/file",@"kind":@"Page"}];
    NSMutableArray *invalidPatches=[@[
        @{@"turns":@[badLink]},
        @{@"tokens":[NSData dataWithBytes:&negative length:4]},
        @{@"tokens":[NSData dataWithBytes:&invalid length:4]},
        @{@"tokens":[NSMutableData dataWithLength:3]},
        @{@"tokens":[NSMutableData dataWithLength:32769*4]},
        @{@"budget":@(-1)},@{@"think":@2},@{@"turns":@[@{@"prompt":@"Incomplete"}]},
        @{@"tokens":visualTokens,@"visuals":@"invalid"},
        @{@"tokens":visualTokens,@"visuals":@[@0]},
        @{@"tokens":visualTokens,@"visuals":@[two,one]},
        @{@"tokens":visualTokens,@"visuals":@[one,one]},
        @{@"tokens":[visualTokens subdataWithRange:{0,visualTokens.length-4}],@"visuals":@[two]}
    ] mutableCopy];
    auto nonfinite=[&](float x){
        NSMutableData *data=[pair mutableCopy];
        [data replaceBytesInRange:{data.length-sizeof(float),sizeof(float)} withBytes:&x];
        return data;
    };
    for(NSDictionary *fields in @[
        @{@"start":@0},@{@"start":@(-1)},@{@"start":@1},@{@"start":@2.0},@{@"start":@(UINT64_MAX)},
        @{@"cols":@0},@{@"cols":@"2"},@{@"cols":@2.5},@{@"rows":@0},@{@"rows":@YES},
        @{@"data":@"invalid"},@{@"data":single},@{@"data":nonfinite(INFINITY)},@{@"data":nonfinite(NAN)}
    ]){
        NSMutableDictionary *item=[one mutableCopy];
        [item addEntriesFromDictionary:fields];
        [invalidPatches addObject:@{@"tokens":visualTokens,@"visuals":@[item]}];
    }
    for(NSUInteger i=1;i<=4;++i){
        NSMutableData *altered=[visualTokens mutableCopy];
        int wrong=18;
        [altered replaceBytesInRange:{4*i,4} withBytes:&wrong];
        [invalidPatches addObject:@{@"tokens":altered,@"visuals":@[one,two]}];
    }
    for(NSDictionary *patch in invalidPatches){
        NSMutableDictionary *broken=[valid mutableCopy];
        [broken addEntriesFromDictionary:patch];
        error=nil;
        check(![first save:broken error:&error] && error && error.code!=QwenHistoryConflict,
              "Saved invalid chat data");
        NSData *blob=[NSPropertyListSerialization dataWithPropertyList:broken format:NSPropertyListBinaryFormat_v1_0
                                                              options:0 error:nil];
        overwrite(file,"UPDATE chats SET payload=?1",blob);
        error=nil;
        check(![second load:b error:&error] && error && error.code!=QwenHistoryConflict,
              "Loaded invalid chat data");
    }
    overwrite(file,"UPDATE chats SET payload=x'1234'");
    check(![first load:b error:nil] && [first list:nil].count==1,"Broken payload affected summaries");
    overwrite(file,"PRAGMA user_version=99");
    error=nil;
    check(![[QwenHistory alloc] initWithDirectory:dir error:&error] && error,"Accepted a future schema");
    overwrite(file,"PRAGMA user_version=1");
    check([openStore(dir) remove:b revision:1 error:nil],"History unusable after version rejection");

    NSURL *other=[dir URLByAppendingPathComponent:@"Linked store" isDirectory:YES];
    NSURL *link=[other URLByAppendingPathComponent:@"history.sqlite3"];
    check(!mkdir(other.fileSystemRepresentation,0700) &&
          !symlink(file.fileSystemRepresentation,link.fileSystemRepresentation),"Creating temporary symlink");
    error=nil;
    check(![[QwenHistory alloc] initWithDirectory:other error:&error] && error,"Followed a linked database");
}

int main() {
    @autoreleasepool {
        NSFileManager *fm=NSFileManager.defaultManager;
        NSURL *root=[fm.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
        if(![fm createDirectoryAtURL:root withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions:@(0700)}
                               error:nil]) return 1;
        bool passed=false;
        try {
            @autoreleasepool {test([root URLByAppendingPathComponent:@"History test" isDirectory:YES]);}
            passed=true;
        } catch(const std::exception &e) {std::cerr<<e.what()<<'\n';}
        if(![fm removeItemAtURL:root error:nil] || !passed) return 1;
        std::cout<<"Local history persistence, revisions, permissions and validation passed.\n";
        return 0;
    }
}
