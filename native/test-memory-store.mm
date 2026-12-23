// Standalone Foundation + SQLite tests with synthetic embeddings and disposable data.
#include "memory-store.h"
#include <cmath>
#include <iostream>
#include <stdexcept>

using q4::MemoryStore;

static void check(bool ok,const char *message) {
    if(!ok) throw std::runtime_error(message);
}

static int scalar(NSURL *dir,const char *sql) {
    NSURL *file=[dir URLByAppendingPathComponent:@"memories.sqlite3"];
    sqlite3 *db=nullptr;
    sqlite3_stmt *q=nullptr;
    bool ok=sqlite3_open_v2(file.fileSystemRepresentation,&db,SQLITE_OPEN_READONLY,nullptr)==SQLITE_OK &&
            sqlite3_prepare_v2(db,sql,-1,&q,nullptr)==SQLITE_OK && sqlite3_step(q)==SQLITE_ROW;
    int result=ok?sqlite3_column_int(q,0):0;
    sqlite3_finalize(q);
    sqlite3_close(db);
    check(ok,"Reading stored memory data");
    return result;
}

static void testKeywords(NSURL *dir) {
    NSString *category=@"food' OR 1=1 --", *fact=@"Mint tea in القاهرة 🍃";
    sqlite3_int64 saved;
    {
        MemoryStore store(dir);
        saved=store.store(fact,category);
        for(int i=0;i<6;++i) store.store([NSString stringWithFormat:@"Tea blend %d",i],@"drinks");
    }
    MemoryStore store(dir);
    auto hits=store.recall(@"TEA, القاهرة؟");
    check(hits.size()==5 && hits[0].id==saved && hits[0].timestamp>0 &&
          [hits[0].content isEqual:fact] && [hits[0].category isEqual:category] &&
          hits[0].score>hits[1].score,"Persistence, keyword ranking or default limit");
    check(store.recall(@"tea",2).size()==2 && store.recall(@"tea",0).empty(),"Explicit limits");
    check(store.recall(@"rosemary").empty() && store.recall(@"  ").empty(),"Unrelated keyword hit");
    check([store.categories() isEqual:@[@"drinks",category]],"Category list for the Forget menu");
    check(store.forget_all(category)==1 && store.recall(@"القاهرة").empty(),"Literal category deletion");
    check(store.forget_all(@"")==0,"An empty category deleted every memory");
    check(store.forget_all()==6 && store.recall(@"tea").empty(),"Clear all memories");
}

static void testEmbeddings(NSURL *dir) {
    {
        MemoryStore store(dir,[](NSString *text) -> std::vector<float> {
            if([text isEqual:@"bicycle"]) return {1,0};
            if([text isEqual:@"bus"]) return {40,30};
            return {0,0};
        });
        store.store(@"bicycle",@"travel");
        store.store(@"bus",@"travel");
        store.store(@"tram",@"travel");
    }
    check(scalar(dir,"SELECT count(*) FROM memories WHERE typeof(embedding)='blob' AND length(embedding)=8")==2 &&
          scalar(dir,"SELECT count(*) FROM memories WHERE content='tram' AND embedding IS NULL")==1,
          "Vector storage or zero vector handling");
    MemoryStore(dir).store(@"ferry",@"travel");
    MemoryStore store(dir,[](NSString *text) -> std::vector<float> {
        if([text isEqual:@"pedal"]) return {2,0};
        if([text isEqual:@"bus"]) return {0,1,0};
        if([text isEqual:@"bicycle"]) return {0,0};
        return {0,-1};
    });
    // A raw dot product favors the bus. Cosine similarity favors the bicycle.
    auto hits=store.recall(@"pedal",2);
    check(hits.size()==2 && [hits[0].content isEqual:@"bicycle"] && [hits[1].content isEqual:@"bus"] &&
          std::abs(hits[0].score-1)<1e-6 && std::abs(hits[1].score-0.8)<1e-6,"Stored cosine ranking");
    for(NSString *query in @[@"tram",@"ferry",@"bus",@"bicycle"]){
        auto match=store.recall(query,1);
        check(match.size()==1 && [match[0].content isEqual:query],"Keyword fallback for unusable vectors");
    }
    MemoryStore unavailable(dir,[](NSString *) -> std::vector<float> {
        throw std::runtime_error("Offline");
    });
    check(unavailable.recall(@"bicycle").size()==1,"Failed query embedding prevented keyword recall");
    store.forget_all();
}

static void testCompaction(NSURL *dir) {
    auto embed=[](NSString *text) -> std::vector<float> {
        if([text isEqual:@"woodland"] || ([text containsString:@"Birch"] && [text containsString:@"Maple"]))
            return {1,0};
        return {0,1};
    };
    sqlite3_int64 latest;
    {
        MemoryStore store(dir,embed);
        store.store(@"Birch",@"trees");
        store.store(@"Amber",@"colors");
        store.store(@"Maple",@"trees");
        store.store(@"Indigo",@"colors");
        for(int i=0;i<496;++i)
            store.store([NSString stringWithFormat:@"Archive item %d",i],i%2?@"trees":@"colors");
        check(store.summarize_and_compact()==0 && scalar(dir,"SELECT count(*) FROM memories")==500,
              "Compaction ran at or below 500");
        // Fail after the first summary has already replaced its source rows.
        int calls=0;
        MemoryStore broken(dir,[&](NSString *text){
            if(++calls==3) throw std::runtime_error("Embedding unavailable");
            return embed(text);
        });
        bool failed=false;
        try {broken.store(@"Should roll back",@"trees");}
        catch(const std::runtime_error &){failed=true;}
        check(failed && calls==3 && scalar(dir,"SELECT count(*) FROM memories")==500 &&
              scalar(dir,"SELECT count(*) FROM memories WHERE content IN ('Amber','Birch','Indigo','Maple')")==4,
              "Failed compaction changed the database");
        latest=store.store(@"Newest cedar",@"trees");
        check(scalar(dir,"SELECT count(*) FROM memories")<=500,"Automatic compaction did not run");
    }
    auto hits=MemoryStore(dir,embed).recall(@"woodland",1);
    check(hits.size()==1 && [hits[0].category isEqual:@"trees"] && [hits[0].content containsString:@"Birch"] &&
          [hits[0].content containsString:@"Maple"],"Old facts were not summarized and re-embedded");
    MemoryStore store(dir);
    auto newest=store.recall(@"cedar");
    check(newest.size()==1 && newest[0].id==latest && [newest[0].content isEqual:@"Newest cedar"],
          "Compaction changed the newest row");
    for(int i=0;i<100;++i) store.store([NSString stringWithFormat:@"Recent item %d",i],@"colors");
    auto first=store.recall(@"Birch");
    check(first.size()==1 && first[0].id==hits[0].id,"Recent summary was immediately compacted again");
    check(store.forget_all(@"trees")>0 && store.recall(@"Birch Maple cedar").empty() &&
          !store.recall(@"Amber").empty(),"Category boundaries lost during compaction");
    store.forget_all();
}

static void testManualCompaction(NSURL *dir) {
    MemoryStore store(dir);
    // Simulate a bulk import, bypassing store()'s automatic compaction.
    sqlite3 *db=nullptr;
    auto file=[dir URLByAppendingPathComponent:@"memories.sqlite3"];
    bool imported=sqlite3_open_v2(file.fileSystemRepresentation,&db,SQLITE_OPEN_READWRITE,nullptr)==SQLITE_OK &&
        sqlite3_exec(db,"WITH RECURSIVE seq(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM seq WHERE n<501)"
            " INSERT INTO memories(timestamp,category,content)"
            " SELECT n,CASE WHEN n<=110 THEN CAST(n AS TEXT) ELSE 'travel' END,'Paris' FROM seq",
            nullptr,nullptr,nullptr)==SQLITE_OK;
    sqlite3_close(db);
    check(imported,"Bulk import failed");
    int removed=store.summarize_and_compact();
    check(removed>0 && scalar(dir,"SELECT count(*) FROM memories")==501-removed &&
          store.categories().count==111 && store.summarize_and_compact()==0,
          "Manual compaction failed with sparse categories");
}

int main() {
    @autoreleasepool {
        NSFileManager *fm=NSFileManager.defaultManager;
        NSURL *dir=[fm.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        bool passed=false;
        try {
            testKeywords(dir);
            testEmbeddings(dir);
            testCompaction(dir);
            testManualCompaction(dir);
            passed=true;
        } catch(const std::exception &e) {std::cerr<<e.what()<<'\n';}
        if(![fm removeItemAtURL:dir error:nil] || !passed) return 1;
        std::cout<<"Memory persistence, ranking, deletion and compaction passed.\n";
    }
}
