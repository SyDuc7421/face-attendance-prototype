import Foundation

/// MobileFaceNet recognizer: aligned face in, L2-normalised 512-d vector out.
struct Embedder {
    private let model: ORTModel

    init(model: ORTModel) { self.model = model }

    func embed(aligned: BGRImage) throws -> [Float] {
        let input = aligned.tensor(mean: 127.5, scale: 1 / 127.5, rgb: true)
        let vector = try model.run(input, shape: [1, 3, 112, 112])[0]
        let norm = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return vector.map { $0 / norm }
    }
}
