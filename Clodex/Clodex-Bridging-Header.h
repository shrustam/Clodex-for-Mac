// C libraries for Swift: bzip2 unpacks the speech models' .tar.bz2 archives (the iPhone's Speech/ModelDownloads.swift);
// ONNX Runtime's C API (Vendor/onnxruntime, Shared/Speech/onnxruntime.py --mac) runs them (ML/Ort.swift).
#include <bzlib.h>
#include "onnxruntime_c_api.h"

// An Objective-C exception Swift cannot catch, returned instead of ending the app (03.12.2026: AVAudioNode.installTap
// threw «format mismatch» when the microphone changed; Speaker.swift). Inline here, so no Objective-C file is built.
#import <Foundation/Foundation.h>
static inline NSException * _Nullable ClodexTry(void (NS_NOESCAPE ^ _Nonnull block)(void)) {
    @try { block(); } @catch (NSException *e) { return e; }
    return nil;
}
