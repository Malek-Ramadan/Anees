#pragma once
#include "private-db.h"
#include <cmath>
#include <cstring>

// New records start at revision zero. A successful save advances the stored
// revision by one without mutating the caller's dictionary.
static constexpr NSInteger QwenHistoryConflict = 0x514801;

@interface QwenHistory : NSObject {
    sqlite3 *_db;
}
- (instancetype)initWithDirectory:(NSURL *)dir error:(NSError **)error;
- (NSArray<NSDictionary *> *)list:(NSError **)error;
- (NSDictionary *)load:(NSString *)identifier error:(NSError **)error;
- (BOOL)save:(NSDictionary *)record error:(NSError **)error;
- (BOOL)remove:(NSString *)identifier revision:(NSInteger)revision error:(NSError **)error;
@end

namespace qwen_history {
static BOOL fail(NSError **out, NSString *message, NSInteger code=1) {
    if(out) *out=[NSError errorWithDomain:@"QwenHistory" code:code
                                userInfo:@{NSLocalizedDescriptionKey:message}];
    return NO;
}
static BOOL conflict(NSError **out) {
    return fail(out,@"This chat changed or was deleted in another window.",QwenHistoryConflict);
}
static BOOL sqlFailure(sqlite3 *db,NSError **out) {
    return fail(out,[NSString stringWithFormat:@"Chat history error — %s",
                     db?sqlite3_errmsg(db):"Cannot open database"]);
}
struct Statement: qwen_db::Statement {
    bool prepare(sqlite3 *db,const char *sql,NSError **error) {
        return qwen_db::Statement::prepare(db,sql) || sqlFailure(db,error);
    }
    BOOL write(sqlite3 *db,NSError **error) {
        if(sqlite3_step(s)!=SQLITE_DONE) return sqlFailure(db,error);
        return sqlite3_changes(db)==1 || conflict(error);
    }
};

static bool uuid(NSString *value) {
    return [value isKindOfClass:NSString.class] && value.length==36 &&
           [[NSUUID alloc] initWithUUIDString:value]!=nil;
}
static bool number(NSNumber *value,NSInteger maximum) {
    return [value isKindOfClass:NSNumber.class] && value.integerValue>=0 &&
           value.integerValue<=maximum && [value isEqualToNumber:@(value.integerValue)];
}
static bool visualIndex(NSNumber *n,NSInteger maximum) {
    return number(n,maximum) && CFGetTypeID((__bridge CFTypeRef)n)!=CFBooleanGetTypeID() &&
           !CFNumberIsFloatType((__bridge CFNumberRef)n);
}
static NSArray *validatedVisuals(NSArray *items,NSData *tokens) {
    if(![items isKindOfClass:NSArray.class] || items.count>4096) return nil;
    static_assert(sizeof(float)==4);
    auto token=[&](NSUInteger index) {
        uint32_t id;
        std::memcpy(&id,static_cast<const unsigned char *>(tokens.bytes)+index*4,4);
        return id;
    };
    NSMutableArray *clean=[NSMutableArray arrayWithCapacity:items.count];
    NSUInteger next=1,total=0;
    for(NSDictionary *item in items){
        if(![item isKindOfClass:NSDictionary.class] || !visualIndex(item[@"start"],32768) ||
           !visualIndex(item[@"cols"],144) || !visualIndex(item[@"rows"],144)) return nil;
        NSUInteger start=[item[@"start"] unsignedIntegerValue],cols=[item[@"cols"] unsignedIntegerValue],
                   rows=[item[@"rows"] unsignedIntegerValue],count=cols*rows;
        NSData *data=item[@"data"];
        if(!count || count>144 || total+count>4096 || start<next || start+count>=tokens.length/4 ||
           ![data isKindOfClass:NSData.class] || data.length!=count*2048*sizeof(float)) return nil;
        if(token(start-1)!=248053 || token(start+count)!=248054) return nil;
        for(NSUInteger i=start;i<start+count;++i) if(token(i)!=248056) return nil;
        const auto bytes=static_cast<const unsigned char *>(data.bytes);
        for(NSUInteger i=0;i<data.length;i+=sizeof(float)){
            float value;
            std::memcpy(&value,bytes+i,sizeof(value));
            if(!std::isfinite(value)) return nil;
        }
        [clean addObject:@{@"start":@(start),@"cols":@(cols),@"rows":@(rows),@"data":[data copy]}];
        next=start+count+2; // Reserve both the closing marker and the next opening marker.
        total+=count;
    }
    return [clean copy];
}
static NSDictionary *summary(Statement &q,NSError **error) {
    NSString *identifier=q.string(0),*title=q.string(1);
    double updated=sqlite3_column_double(q.s,2);
    auto count=sqlite3_column_int64(q.s,3),revision=sqlite3_column_int64(q.s,4);
    if(!uuid(identifier) || !title || !std::isfinite(updated) || count<0 || revision<1) {
        fail(error,@"Invalid saved chat summary.");
        return nil;
    }
    return @{@"id":identifier,@"title":title,@"updated":[NSDate dateWithTimeIntervalSince1970:updated],
             @"count":@(count),@"revision":@(revision)};
}
// Validate both directions. The transcript can include a stopped first turn
// with no committed model tokens, or an answer truncated mid-turn.
static NSDictionary *payload(NSDictionary *record) {
    if(![record isKindOfClass:NSDictionary.class]) return nil;
    NSData *tokens=record[@"tokens"];
    NSString *muse=record[@"museFormat"];
    if(muse && (![@[@"Q4_K_M",@"IQ3_S",@"IQ2_XS"] containsObject:muse] || record[@"visuals"])) return nil;
    NSString *gemma=record[@"gemmaFormat"];
    if(gemma && (![gemma isEqual:@"QAT Q4_K_XL"] || muse || record[@"visuals"])) return nil;
    const uint32_t vocabulary=gemma?262144u:muse?202048u:248320u,opening=gemma?2u:200000u;
    NSArray *turns=record[@"turns"];
    if(![turns isKindOfClass:NSArray.class] || ![tokens isKindOfClass:NSData.class] ||
       !number(record[@"think"],1) || !number(record[@"budget"],UINT32_MAX) ||
       tokens.length%4 || tokens.length>32768*4) return nil;
    static_assert(sizeof(int)==4);
    auto bytes=static_cast<const unsigned char *>(tokens.bytes);
    for(NSUInteger i=0;i<tokens.length;i+=4){
        uint32_t token;
        std::memcpy(&token,bytes+i,4);
        if(token>=vocabulary || ((muse || gemma) && !i && token!=opening)) return nil;
    }
    auto clean=[NSMutableArray arrayWithCapacity:turns.count];
    NSArray *fields=@[@"prompt",@"body",@"thought",@"notice"];
    for(NSDictionary *turn in turns){
        if(![turn isKindOfClass:NSDictionary.class]) return nil;
        for(NSString *key in fields)
            if(![turn[key] isKindOfClass:NSString.class]) return nil;
        NSMutableDictionary *row=[[turn dictionaryWithValuesForKeys:fields] mutableCopy];
        NSArray *wiki=turn[@"wiki"];
        if(wiki){
            if(![wiki isKindOfClass:NSArray.class] || wiki.count>2) return nil;
            for(NSString *title in wiki)
                if(![title isKindOfClass:NSString.class] || !title.length || title.length>240 ||
                   [title rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound) return nil;
            row[@"wiki"]=[wiki copy];
        }
        NSString *spoken=turn[@"spoken"];
        if(spoken){
            if(![spoken isKindOfClass:NSString.class] || spoken.length>100000) return nil;
            row[@"spoken"]=[spoken copy];
        }
        NSArray *sources=turn[@"sources"];
        if(sources){
            NSString *info=turn[@"webInfo"];
            if(![sources isKindOfClass:NSArray.class] || sources.count>8 ||
               ![info isKindOfClass:NSString.class] || info.length>200) return nil;
            auto checked=[NSMutableArray new];
            for(NSDictionary *src in sources){
                if(![src isKindOfClass:NSDictionary.class]) return nil;
                NSString *link=src[@"url"],*title=src[@"title"],*kind=src[@"kind"];
                if(![link isKindOfClass:NSString.class] || link.length>8192 ||
                   ![title isKindOfClass:NSString.class] || title.length>300 ||
                   (![kind isEqual:@"Page"] && ![kind isEqual:@"Snippet"])) return nil;
                NSURL *url=[NSURL URLWithString:link];
                if(![url.scheme.lowercaseString isEqual:@"https"] || !url.host.length || url.user || url.password) return nil;
                [checked addObject:@{@"title":title,@"url":link,@"kind":kind}];
            }
            row[@"sources"]=[checked copy];
            row[@"webInfo"]=info;
        }
        NSArray *exports=turn[@"exports"];
        if(exports){
            if(![exports isKindOfClass:NSArray.class] || exports.count>8) return nil;
            auto checked=[NSMutableArray new];
            for(NSDictionary *item in exports){
                if(![item isKindOfClass:NSDictionary.class]) return nil;
                NSString *name=item[@"name"],*ext=item[@"ext"];
                NSNumber *fromTag=item[@"fromTag"],*size=item[@"byteSize"];
                if(![name isKindOfClass:NSString.class] || !name.length || name.length>140 ||
                   [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound ||
                   [name containsString:@"/"] || [name containsString:@"\\"] ||
                   ![ext isKindOfClass:NSString.class] || !ext.length || ext.length>12 ||
                   !number(fromTag,1) || !number(size,64*1024*1024)) return nil;
                [checked addObject:@{@"name":name,@"ext":ext,@"fromTag":@([fromTag boolValue]),@"byteSize":size}];
            }
            row[@"exports"]=[checked copy];
        }
        [clean addObject:[row copy]];
    }
    NSMutableDictionary *result=[@{@"turns":[clean copy],@"tokens":tokens,@"think":@([record[@"think"] boolValue]),
                                     @"budget":record[@"budget"]} mutableCopy];
    if(muse) result[@"museFormat"]=muse;
    if(gemma) result[@"gemmaFormat"]=gemma;
    if(record[@"visuals"]){
        NSArray *items=validatedVisuals(record[@"visuals"],tokens);
        if(!items) return nil;
        result[@"visuals"]=items;
    }
    return [result copy];
}
} // namespace qwen_history

@implementation QwenHistory
- (instancetype)initWithDirectory:(NSURL *)dir error:(NSError **)error {
    using namespace qwen_history;
    if(!(self=[super init])) return nil;
    if(!qwen_db::openPrivate(dir,@"history.sqlite3",&_db,error)) return nil;
    auto exec=[&](const char *sql){
        return sqlite3_exec(_db,sql,nullptr,nullptr,nullptr)==SQLITE_OK || sqlFailure(_db,error);
    };
    if(!exec("BEGIN IMMEDIATE")) return nil;
    int version;
    {
        Statement q;
        if(!q.prepare(_db,"PRAGMA user_version",error)) return nil;
        if(sqlite3_step(q.s)!=SQLITE_ROW){ sqlFailure(_db,error); return nil; }
        version=sqlite3_column_int(q.s,0);
    }
    // A failed initialization closes the connection and rolls back the migration.
    if(!version){
        if(!exec("CREATE TABLE chats(id TEXT PRIMARY KEY COLLATE NOCASE NOT NULL,title TEXT NOT NULL,"
                 "updated REAL NOT NULL,turns INTEGER NOT NULL,revision INTEGER NOT NULL,payload BLOB NOT NULL);"
                 "CREATE INDEX summaries ON chats(updated DESC,id,title,turns,revision);"
                 "PRAGMA user_version=1")) return nil;
    }else if(version!=1){
        fail(error,@"This chat history needs a different version of Anees."); return nil;
    }
    if(!exec("COMMIT")) return nil;
    return self;
}
- (void)dealloc { if(_db) sqlite3_close_v2(_db); }

- (NSArray<NSDictionary *> *)list:(NSError **)error {
    using namespace qwen_history;
    @synchronized(self){
        Statement q;
        if(!q.prepare(_db,"SELECT id,title,updated,turns,revision FROM chats ORDER BY updated DESC,id",error)) return nil;
        auto rows=[NSMutableArray new];
        int rc;
        while((rc=sqlite3_step(q.s))==SQLITE_ROW){
            auto row=summary(q,error);
            if(!row) return nil;
            [rows addObject:row];
        }
        if(rc!=SQLITE_DONE){ sqlFailure(_db,error); return nil; }
        return [rows copy];
    }
}
- (NSDictionary *)load:(NSString *)identifier error:(NSError **)error {
    using namespace qwen_history;
    @synchronized(self){
        if(!uuid(identifier)){ fail(error,@"Invalid chat identifier."); return nil; }
        Statement q;
        if(!q.prepare(_db,"SELECT id,title,updated,turns,revision,payload FROM chats WHERE id=?1",error)) return nil;
        if(!q.text(1,identifier)){ sqlFailure(_db,error); return nil; }
        int rc=sqlite3_step(q.s);
        if(rc==SQLITE_DONE){ conflict(error); return nil; }
        if(rc!=SQLITE_ROW){ sqlFailure(_db,error); return nil; }
        NSMutableDictionary *record=[summary(q,error) mutableCopy];
        if(!record) return nil;
        const void *bytes=sqlite3_column_blob(q.s,5);
        NSData *blob=[NSData dataWithBytes:bytes length:sqlite3_column_bytes(q.s,5)];
        NSPropertyListFormat format=NSPropertyListOpenStepFormat;
        id object=[NSPropertyListSerialization propertyListWithData:blob options:NSPropertyListImmutable
                                                              format:&format error:nil];
        for(NSArray *keys in @[@[@"museFormat",@"museTokens"],@[@"gemmaFormat",@"gemmaTokens"]]){
            NSString *format=keys[0],*tokens=keys[1];
            if(![object isKindOfClass:NSDictionary.class] || !(object[format] || object[tokens])) continue;
            if(!object[format] || !object[tokens] || object[@"tokens"]){
                fail(error,@"Invalid saved model format."); return nil;
            }
            NSMutableDictionary *decoded=[object mutableCopy];
            decoded[@"tokens"]=decoded[tokens];
            [decoded removeObjectForKey:tokens];
            object=decoded;
        }
        auto data=format==NSPropertyListBinaryFormat_v1_0?payload(object):nil;
        if(!data || [data[@"turns"] count]!=[record[@"count"] unsignedIntegerValue]){
            fail(error,@"Saved chat data is invalid."); return nil;
        }
        [record addEntriesFromDictionary:data];
        return [record copy];
    }
}
- (BOOL)save:(NSDictionary *)record error:(NSError **)error {
    using namespace qwen_history;
    auto data=payload(record);
    if(!data || !uuid(record[@"id"]) || ![record[@"title"] isKindOfClass:NSString.class] ||
       !number(record[@"revision"],NSIntegerMax-1))
        return fail(error,@"Cannot save invalid chat data.");
    // Older builds must reject Muse and Gemma IDs instead of replaying them
    // with a different vocabulary. Legacy Qwen payloads remain unchanged.
    if(data[@"museFormat"] || data[@"gemmaFormat"]){
        NSMutableDictionary *encoded=[data mutableCopy];
        encoded[data[@"museFormat"]?@"museTokens":@"gemmaTokens"]=encoded[@"tokens"];
        [encoded removeObjectForKey:@"tokens"];
        data=encoded;
    }
    NSData *blob=[NSPropertyListSerialization dataWithPropertyList:data format:NSPropertyListBinaryFormat_v1_0
                                                            options:0 error:error];
    if(!blob) return NO;
    NSInteger revision=[record[@"revision"] integerValue];
    @synchronized(self){
        Statement q;
        // Compare and write in one SQLite statement, including across app processes.
        const char *sql=revision?
            "UPDATE chats SET title=?2,updated=?3,turns=?4,payload=?5,revision=revision+1 WHERE id=?1 AND revision=?6":
            "INSERT INTO chats(id,title,updated,turns,payload,revision) VALUES(?1,?2,?3,?4,?5,1) ON CONFLICT(id) DO NOTHING";
        if(!q.prepare(_db,sql,error)) return NO;
        if(!q.text(1,record[@"id"]) || !q.text(2,record[@"title"]) ||
           sqlite3_bind_double(q.s,3,NSDate.date.timeIntervalSince1970)!=SQLITE_OK ||
           sqlite3_bind_int64(q.s,4,[data[@"turns"] count])!=SQLITE_OK ||
           sqlite3_bind_blob64(q.s,5,blob.bytes,blob.length,SQLITE_TRANSIENT)!=SQLITE_OK ||
           (revision && sqlite3_bind_int64(q.s,6,revision)!=SQLITE_OK)) return sqlFailure(_db,error);
        return q.write(_db,error);
    }
}
- (BOOL)remove:(NSString *)identifier revision:(NSInteger)revision error:(NSError **)error {
    using namespace qwen_history;
    if(!uuid(identifier) || revision<1) return fail(error,@"Invalid chat identifier or revision.");
    @synchronized(self){
        Statement q;
        if(!q.prepare(_db,"DELETE FROM chats WHERE id=?1 AND revision=?2",error)) return NO;
        if(!q.text(1,identifier) || sqlite3_bind_int64(q.s,2,revision)!=SQLITE_OK) return sqlFailure(_db,error);
        return q.write(_db,error);
    }
}
@end
