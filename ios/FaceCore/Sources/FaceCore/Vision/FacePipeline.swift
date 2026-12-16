import Foundation

public struct FaceAnalysis {
    public let faces: Int
    public let face: Face?          // the largest one
    public let sharpness: Float     // variance of the Laplacian over the aligned face

    public init(faces: Int, face: Face?, sharpness: Float) {
        self.faces = faces
        self.face = face
        self.sharpness = sharpness
    }
}

/// Detection, liveness and embedding with the same ONNX files the server uses.
public final class FacePipeline {
    private let detector: SCRFD
    private let embedder: Embedder
    private let antiSpoof: Liveness

    public init(modelDir: URL, useCoreML: Bool) throws {
        func load(_ name: String) throws -> ORTModel {
            try ORTModel(modelDir.appendingPathComponent(name), useCoreML: useCoreML)
        }
        detector = SCRFD(model: try load("det_500m.onnx"))
        embedder = Embedder(model: try load("w600k_mbf.onnx"))
        antiSpoof = Liveness(v2: try load("MiniFASNetV2.onnx"), v1se: try load("MiniFASNetV1SE.onnx"))
    }

    public func analyze(_ image: BGRImage) throws -> FaceAnalysis {
        let faces = try detector.detect(image)
        let largest = faces.max { $0.area < $1.area }
        let sharpness = largest.map { Self.sharpness(Aligner.align(image, kps: $0.kps)) } ?? 0
        return FaceAnalysis(faces: faces.count, face: largest, sharpness: sharpness)
    }

    public func liveness(_ image: BGRImage, face: Face) throws -> Float {
        try antiSpoof.score(image, face: face)
    }

    public func embed(_ image: BGRImage, face: Face) throws -> [Float] {
        try embedder.embed(aligned: Aligner.align(image, kps: face.kps))
    }

    static func sharpness(_ image: BGRImage) -> Float {
        let w = image.width, h = image.height
        let gray = (0..<(w * h)).map { i in
            0.114 * Float(image.pixels[i * 3]) + 0.587 * Float(image.pixels[i * 3 + 1])
                + 0.299 * Float(image.pixels[i * 3 + 2])
        }
        var values: [Float] = []
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                values.append(gray[i - 1] + gray[i + 1] + gray[i - w] + gray[i + w] - 4 * gray[i])
            }
        }
        let mean = values.reduce(0, +) / Float(values.count)
        return values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(values.count)
    }
}
