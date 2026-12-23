#pragma once
#include "private-db.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <functional>
#include <map>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace q4 {
struct Memory {
    sqlite3_int64 id;
    double timestamp;
    NSString *category, *content;
    double score=0;
};

// Use one connection per caller. A write and its compaction share one transaction.
class MemoryStore {
public:
    using Embedding=std::vector<float>;
    using Embed=std::function<Embedding(NSString *)>;

    explicit MemoryStore(NSURL *directory,Embed embed={}):embed(std::move(embed)) {
        NSError *error=nil;
        sqlite3 *connection=nullptr;
        if(!qwen_db::openPrivate(directory,@"memories.sqlite3",&connection,&error))
            throw std::runtime_error(error.localizedDescription.UTF8String);
        db.reset(connection);
        exec("CREATE TABLE IF NOT EXISTS memories("
             "id INTEGER PRIMARY KEY AUTOINCREMENT,timestamp REAL NOT NULL,"
             "category TEXT NOT NULL,content TEXT NOT NULL,embedding BLOB)");
    }

    sqlite3_int64 store(NSString *content,NSString *category) {
        if(!category || ![content stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length)
            throw std::invalid_argument("A memory needs content and a category.");
        auto vector=embedding(content);
        Transaction transaction(*this);
        auto id=insert(NSDate.date.timeIntervalSince1970,category,content,vector);
        compact();
        transaction.commit();
        return id;
    }

    std::vector<Memory> recall(NSString *query,int top_k=5) const {
        if(top_k<=0 || ![query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length)
            return {};
        Embedding target;
        if(embed){
            try {target=embedding(query);}
            catch(const std::exception &) { /* Query encoding failed. Use keywords for this request. */ }
        }
        const double targetNorm=normSquared(target);
        auto terms=keywords(query);
        std::vector<Memory> hits;
        Query rows(db.get(),"SELECT id,timestamp,category,content,embedding FROM memories ORDER BY timestamp DESC,id DESC");
        while(rows.next()) @autoreleasepool {
            auto row=rows.memory();
            if(!rows.cosine(target,targetNorm,row.score) && terms.count){
                auto words=keywords(row.content);
                [words intersectSet:terms];
                row.score=double(words.count)/terms.count;
            }
            if(row.score>0) hits.push_back(row);
        }
        // The database order breaks ties in favor of the newest facts.
        std::stable_sort(hits.begin(),hits.end(),[](const Memory &a,const Memory &b){return a.score>b.score;});
        if(hits.size()>size_t(top_k)) hits.resize(top_k);
        return hits;
    }

    NSArray<NSString *> *categories() const {
        Query q(db.get(),"SELECT DISTINCT category FROM memories ORDER BY category");
        auto names=[NSMutableArray<NSString *> new];
        while(q.next()){
            auto name=q.string(0);
            if(!name) throw std::runtime_error("Invalid memory category.");
            [names addObject:name];
        }
        return [names copy];
    }

    int forget_all(NSString *category=nil) {
        Query q(db.get(),category?"DELETE FROM memories WHERE category=?":"DELETE FROM memories");
        if(category && !q.text(1,category)) fail(db.get());
        q.next();
        return sqlite3_changes(db.get());
    }

    int summarize_and_compact() {
        Transaction transaction(*this);
        int removed=compact();
        transaction.commit();
        return removed;
    }

private:
    std::unique_ptr<sqlite3,decltype(&sqlite3_close_v2)> db{nullptr,sqlite3_close_v2};
    Embed embed;

    [[noreturn]] static void fail(sqlite3 *db) {
        throw std::runtime_error(std::string("Memory store error — ")+sqlite3_errmsg(db));
    }
    void exec(const char *sql) {
        if(sqlite3_exec(db.get(),sql,nullptr,nullptr,nullptr)!=SQLITE_OK) fail(db.get());
    }
    struct Transaction {
        MemoryStore &store;
        bool committed=false;
        explicit Transaction(MemoryStore &store):store(store) {store.exec("BEGIN IMMEDIATE");}
        void commit() {store.exec("COMMIT"); committed=true;}
        ~Transaction() {
            if(!committed) sqlite3_exec(store.db.get(),"ROLLBACK",nullptr,nullptr,nullptr);
        }
    };
    struct Query:qwen_db::Statement {
        Query(sqlite3 *db,const char *sql) {if(!prepare(db,sql)) fail(db);}
        bool next() {
            int rc=sqlite3_step(s);
            if(rc!=SQLITE_ROW && rc!=SQLITE_DONE) fail(sqlite3_db_handle(s));
            return rc==SQLITE_ROW;
        }
        Memory memory() {
            Memory row{sqlite3_column_int64(s,0),sqlite3_column_double(s,1),string(2),string(3)};
            if(!row.content || !row.category || !std::isfinite(row.timestamp))
                throw std::runtime_error("Invalid saved memory.");
            return row;
        }
        bool cosine(const Embedding &target,double targetNorm,double &score) {
            if(target.empty() || sqlite3_column_type(s,4)!=SQLITE_BLOB ||
               size_t(sqlite3_column_bytes(s,4))!=target.size()*sizeof(float)) return false;
            auto bytes=static_cast<const unsigned char *>(sqlite3_column_blob(s,4));
            if(!bytes) return false;
            double dot=0,storedNorm=0;
            for(size_t i=0;i<target.size();++i){
                float value;
                std::memcpy(&value,bytes+i*sizeof(float),sizeof(float));
                storedNorm+=double(value)*value;
                dot+=double(value)*target[i];
            }
            if(!storedNorm || !std::isfinite(storedNorm)) return false;
            score=dot/std::sqrt(targetNorm*storedNorm);
            return true;
        }
    };

    static double normSquared(const Embedding &v) {
        double sum=0;
        for(float x:v) sum+=double(x)*x;
        return std::isfinite(sum)?sum:0;
    }
    Embedding embedding(NSString *content) const {
        if(!embed) return {};
        auto result=embed(content);
        if(!normSquared(result)) return {};
        return result;
    }
    static NSMutableSet<NSString *> *keywords(NSString *text) {
        static NSCharacterSet *separator=NSCharacterSet.alphanumericCharacterSet.invertedSet;
        static NSSet *common=[NSSet setWithArray:@[@"the",@"a",@"an",@"i",@"my",@"me",@"you",@"is",@"are",@"was",
            @"do",@"what",@"how",@"which",@"where",@"when",@"and",@"to",@"in",@"of",@"for",@"on",@"it",
            @"ما",@"هو",@"هي",@"في",@"من",@"على",@"هل",@"عن"]];
        NSString *folded=[text stringByFoldingWithOptions:NSCaseInsensitiveSearch|NSDiacriticInsensitiveSearch
                                                  locale:nil];
        auto words=[NSMutableSet setWithArray:[folded componentsSeparatedByCharactersInSet:separator]];
        [words removeObject:@""];
        [words minusSet:common];
        return words;
    }
    sqlite3_int64 insert(double timestamp,NSString *category,NSString *content,const Embedding &v) {
        Query q(db.get(),"INSERT INTO memories(timestamp,category,content,embedding) VALUES(?,?,?,?)");
        if(sqlite3_bind_double(q.s,1,timestamp)!=SQLITE_OK || !q.text(2,category) || !q.text(3,content) ||
           (!v.empty() && sqlite3_bind_blob64(q.s,4,v.data(),v.size()*sizeof(float),SQLITE_TRANSIENT)!=SQLITE_OK))
            fail(db.get());
        q.next();
        return sqlite3_last_insert_rowid(db.get());
    }

    // Deduplicate short facts and extract passages from longer ones.
    static NSString *summary(const Memory *batch,size_t count) {
        auto lines=[NSMutableOrderedSet<NSString *> orderedSet];
        for(size_t i=0;i<count;++i) {
            NSString *text=batch[i].content;
            text=[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if(text.length>140){
                NSUInteger end=[text rangeOfComposedCharacterSequenceAtIndex:140].location;
                NSRange stop=[text rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@".!?。؟\n"]
                                                   options:NSBackwardsSearch range:{0,end}];
                text=stop.location!=NSNotFound?[text substringToIndex:NSMaxRange(stop)]:
                     [[text substringToIndex:end] stringByAppendingString:@"…"];
            }
            for(NSString *line in [text componentsSeparatedByString:@"\n"]){
                if(line.length) [lines addObject:[line hasPrefix:@"• "]?line:[@"• " stringByAppendingString:line]];
            }
        }
        return [lines.array componentsJoinedByString:@"\n"];
    }

    int compact() {
        int total;
        {
            Query count(db.get(),"SELECT count(*) FROM memories");
            count.next();
            total=sqlite3_column_int(count.s,0);
        }
        if(total<=500) return 0;
        // Normally leave the newest 400 untouched. Extend the window only if
        // sparse categories prevent enough same-category merges.
        constexpr size_t batchSize=8;
        std::map<std::string,std::vector<Memory>> groups;
        int removed=0;
        {
            // Insertion order survives clock changes. New summaries keep the
            // facts' timestamps but are spared on the next compaction pass.
            Query q(db.get(),"SELECT id,timestamp,category,content FROM memories ORDER BY id");
            for(int i=0;i<total-1 && (i<total-400 || removed<total-500) && q.next();++i) {
                auto row=q.memory();
                auto &batch=groups[std::string(row.category.UTF8String,
                    [row.category lengthOfBytesUsingEncoding:NSUTF8StringEncoding])];
                if(batch.size()%batchSize) ++removed;
                batch.push_back(row);
            }
        }
        Query erase(db.get(),"DELETE FROM memories WHERE id=?");
        for(auto &entry:groups) {
            auto &rows=entry.second;
            for(size_t i=0;i+1<rows.size();i+=batchSize) {
                size_t n=std::min(batchSize,rows.size()-i);
                auto text=summary(&rows[i],n);
                insert(rows[i+n-1].timestamp,rows[i].category,text,embedding(text));
                for(size_t j=i;j<i+n;++j) {
                    if(sqlite3_bind_int64(erase.s,1,rows[j].id)!=SQLITE_OK) fail(db.get());
                    erase.next();
                    sqlite3_reset(erase.s);
                }
            }
        }
        return removed;
    }
};
} // namespace q4
