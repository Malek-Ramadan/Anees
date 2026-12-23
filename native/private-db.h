#pragma once
#import <Foundation/Foundation.h>
#include <sqlite3.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <cerrno>
#include <cstdlib>

namespace qwen_db {
// Both stores use the app's private directory. The caller owns the returned connection.
static bool openPrivate(NSURL *directory,NSString *filename,sqlite3 **db,NSError **error) {
    *db=nullptr;
    const bool history=[filename isEqual:@"history.sqlite3"];
    NSString *title=history?@"Chat history":@"Memory store";
    NSString *name=title.lowercaseString;
    auto fail=[&](NSString *message) {
        if(error) *error=[NSError errorWithDomain:history?@"QwenHistory":@"MemoryStore" code:1
                                          userInfo:@{NSLocalizedDescriptionKey:message}];
        return false;
    };
    auto privatePath=[&](NSURL *url,bool isDirectory) {
        const char *path=url.fileSystemRepresentation;
        struct stat st;
        if(!path || lstat(path,&st) || st.st_uid!=geteuid() ||
           (isDirectory?!S_ISDIR(st.st_mode):(!S_ISREG(st.st_mode) || st.st_nlink!=1)))
            return fail([NSString stringWithFormat:@"The %@ path is unsafe or unavailable.",name]);
        const mode_t mode=isDirectory?0700:0600;
        if((st.st_mode&07777)!=mode && chmod(path,mode))
            return fail([NSString stringWithFormat:@"Cannot make %@ private.",name]);
        return true;
    };

    if(!directory.isFileURL) return fail([NSString stringWithFormat:@"%@ needs a local folder.",title]);
    if(!filename.length || [filename containsString:@"/"] || [filename containsString:@"\0"] ||
       [filename isEqual:@"."] || [filename isEqual:@".."])
        return fail(@"Invalid database filename.");
    if(![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES
           attributes:@{NSFilePosixPermissions:@(0700)} error:error] || !privatePath(directory,true)) return false;
    // macOS aliases /var to /private/var. Resolve parent components before
    // asking SQLite to reject symlinks in the database path.
    char canonical[PATH_MAX];
    if(!realpath(directory.fileSystemRepresentation,canonical))
        return fail([NSString stringWithFormat:@"Cannot access %@.",name]);
    NSURL *file=[[NSURL fileURLWithFileSystemRepresentation:canonical isDirectory:YES relativeToURL:nil]
                    URLByAppendingPathComponent:filename];
    int fd=open(file.fileSystemRepresentation,O_CREAT|O_EXCL|O_RDWR|O_CLOEXEC,0600);
    if(fd>=0) close(fd);
    else if(errno!=EEXIST) return fail([NSString stringWithFormat:@"Could not create the %@ file.",name]);
    if(!privatePath(file,false)) return false;

    sqlite3 *connection=nullptr;
    const int flags=SQLITE_OPEN_READWRITE|SQLITE_OPEN_FULLMUTEX|SQLITE_OPEN_NOFOLLOW;
    if(sqlite3_open_v2(file.fileSystemRepresentation,&connection,flags,nullptr)!=SQLITE_OK ||
       sqlite3_busy_timeout(connection,2000)!=SQLITE_OK ||
       sqlite3_exec(connection,"PRAGMA secure_delete=ON",nullptr,nullptr,nullptr)!=SQLITE_OK){
        fail([NSString stringWithFormat:@"%@ error — %s",title,
              connection?sqlite3_errmsg(connection):"Cannot open database"]);
        if(connection) sqlite3_close_v2(connection);
        return false;
    }
    *db=connection;
    return true;
}

struct Statement {
    sqlite3_stmt *s=nullptr;
    Statement()=default;
    Statement(const Statement &)=delete;
    Statement &operator=(const Statement &)=delete;
    ~Statement(){sqlite3_finalize(s);}
    bool prepare(sqlite3 *db,const char *sql) {
        if(s) sqlite3_finalize(s);
        return sqlite3_prepare_v2(db,sql,-1,&s,nullptr)==SQLITE_OK;
    }
    bool text(int index,NSString *value) {
        const char *bytes=value.UTF8String;
        return bytes && sqlite3_bind_text64(s,index,bytes,[value lengthOfBytesUsingEncoding:NSUTF8StringEncoding],
                                           SQLITE_TRANSIENT,SQLITE_UTF8)==SQLITE_OK;
    }
    NSString *string(int column) {
        const unsigned char *p=sqlite3_column_text(s,column);
        return p?[[NSString alloc] initWithBytes:p length:sqlite3_column_bytes(s,column)
                                         encoding:NSUTF8StringEncoding]:nil;
    }
};
} // namespace qwen_db
