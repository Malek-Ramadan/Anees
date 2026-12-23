#import <Foundation/Foundation.h>
#include "../../native/tokenizer.h"

// Use exactly the same Qwen BPE and role template as the Mac runtime.
extern "C" NSData *AneesQwenMobileTurn(NSString *path, NSString *question, NSString *identity, BOOL first) {
    try {
        Tokenizer tokenizer(path.fileSystemRepresentation,identity.UTF8String);
        auto tokens=tokenizer.turn(question.UTF8String,first,false);
        return [NSData dataWithBytes:tokens.data() length:tokens.size()*sizeof(int)];
    }catch(const std::exception &){
        return nil;
    }
}
