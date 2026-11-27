// C libraries for Swift: bzip2 unpacks the speech models' .tar.bz2 archives (the iPhone's Speech/ModelDownloads.swift);
// ONNX Runtime's C API (Vendor/onnxruntime, Shared/Speech/onnxruntime.py --mac) runs them (ML/Ort.swift).
#include <bzlib.h>
#include "onnxruntime_c_api.h"
