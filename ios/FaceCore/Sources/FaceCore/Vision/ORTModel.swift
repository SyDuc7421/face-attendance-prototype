import Foundation
import OrtShim

struct ModelError: Error, CustomStringConvertible {
    let description: String
}

/// One ONNX model with a single NCHW float input.
final class ORTModel {
    private let session: OpaquePointer

    init(_ url: URL, useCoreML: Bool) throws {
        var message = [CChar](repeating: 0, count: 512)
        var opened = useCoreML ? ortshim_open(url.path, 1, &message, message.count) : nil
        if opened == nil { opened = ortshim_open(url.path, 0, &message, message.count) }   // CPU fallback
        guard let opened else { throw ModelError(description: String(cString: message)) }
        session = opened
    }

    deinit { ortshim_close(session) }

    func run(_ input: [Float], shape: [Int64]) throws -> [[Float]] {
        var outputs = [OrtShimOutput](repeating: OrtShimOutput(), count: ortshim_output_count(session))
        var message = [CChar](repeating: 0, count: 512)
        let status = ortshim_run(session, input, input.count, shape, shape.count, &outputs, &message, message.count)
        guard status == 0 else { throw ModelError(description: String(cString: message)) }
        defer { ortshim_free_outputs(&outputs, outputs.count) }
        return outputs.map { Array(UnsafeBufferPointer(start: $0.data, count: $0.count)) }
    }
}
