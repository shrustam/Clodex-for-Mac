import Foundation

/// ONNX Runtime's C API from Swift (Vendor/onnxruntime.xcframework): one model, its inputs given by name as float or
/// int64 tensors, its outputs read back flattened with their shapes. Core ML runs what it can (the Neural Engine),
/// the CPU the rest. the phone app's Net with QNN, here Core ML. Not thread-safe: one caller at a time.
final class OrtNet {
    struct Failure: Error, CustomStringConvertible { let description: String }
    enum Value { case float([Float]), int64([Int64]), int32([Int32]) }
    struct Tensor { let value: Value; let shape: [Int64]
        var floats: [Float] { switch value { case .float(let f): return f; case .int64(let i): return i.map(Float.init); case .int32(let i): return i.map(Float.init) } }
        var ints: [Int64] { switch value { case .int64(let i): return i; case .float(let f): return f.map { Int64($0) }; case .int32(let i): return i.map(Int64.init) } }
    }

    static let api: OrtApi = OrtGetApiBase().pointee.GetApi!(UInt32(ORT_API_VERSION))!.pointee
    static let env: OpaquePointer = {
        var env: OpaquePointer?
        _ = api.CreateEnv!(ORT_LOGGING_LEVEL_WARNING, "assistant", &env)
        return env!
    }()
    static let memory: OpaquePointer = {
        var info: OpaquePointer?
        _ = api.CreateCpuMemoryInfo!(OrtArenaAllocator, OrtMemTypeDefault, &info)
        return info!
    }()

    private let session: OpaquePointer
    let inputs: [String]
    let outputs: [String]
    let inputShapes: [[Int64]]
    let name: String

    static func check(_ status: OpaquePointer?) throws {
        guard let status else { return }
        let message = String(cString: api.GetErrorMessage!(status)!)
        api.ReleaseStatus!(status)
        throw Failure(description: message)
    }

    init(_ path: URL, coreML: Bool = true, threads: Int32 = 2) throws {
        name = path.lastPathComponent
        var options: OpaquePointer?
        try Self.check(Self.api.CreateSessionOptions!(&options))
        defer { Self.api.ReleaseSessionOptions!(options) }
        try Self.check(Self.api.SetIntraOpNumThreads!(options, threads))
        // no busy waiting between runs: ONNX Runtime's threads spin after each by default — with faces looked for four
        // times a second they kept a core busy (the heat, owner 26.11.2026)
        try Self.check(Self.api.AddSessionConfigEntry!(options, "session.intra_op.allow_spinning", "0"))
        try Self.check(Self.api.AddSessionConfigEntry!(options, "session.inter_op.allow_spinning", "0"))
        try Self.check(Self.api.SetSessionGraphOptimizationLevel!(options, ORT_ENABLE_ALL))
        if coreML {
            // the Neural Engine where the model allows, the CPU for what Core ML does not take
            // the generic call (the old OrtSessionOptionsAppendExecutionProvider_CoreML throws a C++ exception in 1.32)
            let keys = [strdup("ModelFormat"), strdup("MLComputeUnits")], values = [strdup("MLProgram"), strdup("ALL")]
            defer { (keys + values).forEach { free($0) } }
            var k = keys.map { UnsafePointer<CChar>($0) }, v = values.map { UnsafePointer<CChar>($0) }
            if let status = Self.api.SessionOptionsAppendExecutionProvider!(options, "CoreML", &k, &v, 2) {
                Log.warn("ml", "no Core ML for the model", ["model": path.lastPathComponent, "error": String(cString: Self.api.GetErrorMessage!(status)!)])
                Self.api.ReleaseStatus!(status)
            }
        }
        var session: OpaquePointer?
        let started = Date()
        try Self.check(Self.api.CreateSession!(Self.env, path.path, options, &session))
        self.session = session!
        var allocator: UnsafeMutablePointer<OrtAllocator>?
        try Self.check(Self.api.GetAllocatorWithDefaultOptions!(&allocator))
        func names(_ count: (OpaquePointer?, UnsafeMutablePointer<Int>?) -> OpaquePointer?,
                   _ get: (OpaquePointer?, Int, UnsafeMutablePointer<OrtAllocator>?, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> OpaquePointer?) throws -> [String] {
            var n = 0
            try Self.check(count(session, &n))
            return try (0..<n).map { i in
                var p: UnsafeMutablePointer<CChar>?
                try Self.check(get(session, i, allocator, &p))
                defer { _ = Self.api.AllocatorFree!(allocator, p) }
                return String(cString: p!)
            }
        }
        inputs = try names(Self.api.SessionGetInputCount!, Self.api.SessionGetInputName!)
        outputs = try names(Self.api.SessionGetOutputCount!, Self.api.SessionGetOutputName!)
        var shapes: [[Int64]] = []
        for i in 0..<inputs.count {
            var info: OpaquePointer?
            try Self.check(Self.api.SessionGetInputTypeInfo!(session, i, &info))
            defer { Self.api.ReleaseTypeInfo!(info) }
            var tensor: OpaquePointer?
            try Self.check(Self.api.CastTypeInfoToTensorInfo!(info, &tensor))
            var dims = 0
            try Self.check(Self.api.GetDimensionsCount!(tensor, &dims))
            var shape = [Int64](repeating: 0, count: dims)
            try Self.check(Self.api.GetDimensions!(tensor, &shape, dims))
            shapes.append(shape)
        }
        inputShapes = shapes
        Log.info("ml", "model loaded", ["model": name, "ms": Int(Date().timeIntervalSince(started) * 1000), "inputs": inputs, "outputs": outputs])
    }

    deinit { Self.api.ReleaseSession!(session) }

    /// One run: inputs by name; every output (or only the named ones) as a Tensor.
    func run(_ given: [String: Tensor], outputs wanted: [String]? = nil) throws -> [String: Tensor] {
        var values: [OpaquePointer?] = []
        var buffers: [UnsafeMutableRawPointer] = []
        defer {
            for v in values { Self.api.ReleaseValue!(v) }
            for b in buffers { b.deallocate() }
        }
        for name in inputs {
            guard let t = given[name] else { throw Failure(description: "\(self.name): no input \(name)") }
            var value: OpaquePointer?
            var shape = t.shape
            switch t.value {
            case .float(let f):
                let bytes = f.count * MemoryLayout<Float>.stride
                let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(bytes, 4), alignment: 16)
                f.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress!, byteCount: bytes) }
                buffers.append(buffer)
                try Self.check(Self.api.CreateTensorWithDataAsOrtValue!(Self.memory, buffer, bytes, &shape, shape.count, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &value))
            case .int32(let i):
                let bytes = i.count * MemoryLayout<Int32>.stride
                let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(bytes, 4), alignment: 16)
                i.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress!, byteCount: bytes) }
                buffers.append(buffer)
                try Self.check(Self.api.CreateTensorWithDataAsOrtValue!(Self.memory, buffer, bytes, &shape, shape.count, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32, &value))
            case .int64(let i):
                let bytes = i.count * MemoryLayout<Int64>.stride
                let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(bytes, 8), alignment: 16)
                i.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress!, byteCount: bytes) }
                buffers.append(buffer)
                try Self.check(Self.api.CreateTensorWithDataAsOrtValue!(Self.memory, buffer, bytes, &shape, shape.count, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &value))
            }
            values.append(value)
        }
        let names = wanted ?? outputs
        var results = [OpaquePointer?](repeating: nil, count: names.count)
        let inNames = inputs.map { strdup($0) }, outNames = names.map { strdup($0) }
        defer { (inNames + outNames).forEach { free($0) } }
        var inPtrs = inNames.map { UnsafePointer<CChar>($0) }, outPtrs = outNames.map { UnsafePointer<CChar>($0) }
        var inValues: [OpaquePointer?] = values
        try Self.check(Self.api.Run!(session, nil, &inPtrs, &inValues, inputs.count, &outPtrs, names.count, &results))
        defer { for r in results { Self.api.ReleaseValue!(r) } }
        var out: [String: Tensor] = [:]
        for (i, name) in names.enumerated() {
            guard let r = results[i] else { continue }
            var info: OpaquePointer?
            try Self.check(Self.api.GetTensorTypeAndShape!(r, &info))
            defer { Self.api.ReleaseTensorTypeAndShapeInfo!(info) }
            var count = 0, dims = 0
            var type = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED
            try Self.check(Self.api.GetTensorShapeElementCount!(info, &count))
            try Self.check(Self.api.GetDimensionsCount!(info, &dims))
            try Self.check(Self.api.GetTensorElementType!(info, &type))
            var shape = [Int64](repeating: 0, count: dims)
            try Self.check(Self.api.GetDimensions!(info, &shape, dims))
            var data: UnsafeMutableRawPointer?
            try Self.check(Self.api.GetTensorMutableData!(r, &data))
            if type == ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64 {
                out[name] = Tensor(value: .int64(Array(UnsafeBufferPointer(start: data!.assumingMemoryBound(to: Int64.self), count: count))), shape: shape)
            } else if type == ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32 {
                out[name] = Tensor(value: .int64(UnsafeBufferPointer(start: data!.assumingMemoryBound(to: Int32.self), count: count).map(Int64.init)), shape: shape)
            } else {
                out[name] = Tensor(value: .float(Array(UnsafeBufferPointer(start: data!.assumingMemoryBound(to: Float.self), count: count))), shape: shape)
            }
        }
        return out
    }
}
