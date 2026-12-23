// Use the public CPU/Metal ggml backend shared with llama.framework.
// Disable the optional dynamically loaded ANEForge backend on iPad.
#include "aneforge/whisper-aneforge.h"

whisper_aneforge_context *whisper_aneforge_init(const char *) { return nullptr; }
void whisper_aneforge_encode(whisper_aneforge_context *, int64_t, int64_t,
                            const float *, float *) {}
void whisper_aneforge_free(whisper_aneforge_context *) {}

#define WHISPER_VERSION "1.9.6"
#include "../../build-native/whisper.cpp-1.9.6/src/whisper.cpp"
