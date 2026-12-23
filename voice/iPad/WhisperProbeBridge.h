#pragma once
#include "whisper.h"
#ifdef __OBJC__
#import <Foundation/Foundation.h>
#ifdef __cplusplus
extern "C" {
#endif
NSData * _Nullable AneesQwenMobileTurn(NSString * _Nonnull path, NSString * _Nonnull question,
                                     NSString * _Nonnull identity, BOOL first);
#ifdef __cplusplus
}
#endif
#endif
