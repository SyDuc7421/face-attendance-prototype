import CoreGraphics
import Foundation

public struct Face {
    public let bbox: CGRect
    public let score: Float
    public let kps: [CGPoint]   // left eye, right eye, nose, left mouth, right mouth (image coordinates)

    public init(bbox: CGRect, score: Float, kps: [CGPoint]) {
        self.bbox = bbox
        self.score = score
        self.kps = kps
    }

    var area: CGFloat { bbox.width * bbox.height }
    public var size: CGFloat { min(bbox.width, bbox.height) }
}

/// SCRFD detector, same pre/post-processing as server/engine.py.
struct SCRFD {
    private let model: ORTModel
    private let size = 640
    private let threshold: Float = 0.5
    private let nmsThreshold: CGFloat = 0.4

    init(model: ORTModel) { self.model = model }

    func detect(_ image: BGRImage) throws -> [Face] {
        let r = min(Float(size) / Float(image.height), Float(size) / Float(image.width))
        let nw = Int((Float(image.width) * r).rounded()), nh = Int((Float(image.height) * r).rounded())
        let small = image.resized(to: nw, nh)
        var canvas = [UInt8](repeating: 0, count: size * size * 3)
        for y in 0..<nh {
            canvas.replaceSubrange((y * size * 3)..<((y * size + nw) * 3),
                                   with: small.pixels[(y * nw * 3)..<((y + 1) * nw * 3)])
        }
        let input = BGRImage(width: size, height: size, pixels: canvas)
            .tensor(mean: 127.5, scale: 1 / 128, rgb: true)
        let out = try model.run(input, shape: [1, 3, Int64(size), Int64(size)])

        var faces: [Face] = []
        let scale = CGFloat(r)
        for (level, stride) in [8, 16, 32].enumerated() {
            let cells = size / stride, step = CGFloat(stride)
            let scores = out[level], boxes = out[level + 3], points = out[level + 6]
            for i in 0..<scores.count where scores[i] >= threshold {
                let cell = i / 2     // two anchors per cell
                let cx = CGFloat(cell % cells * stride), cy = CGFloat(cell / cells * stride)
                let box = (0..<4).map { CGFloat(boxes[i * 4 + $0]) * step }
                let kps = (0..<5).map { p in
                    CGPoint(x: (cx + CGFloat(points[i * 10 + p * 2]) * step) / scale,
                            y: (cy + CGFloat(points[i * 10 + p * 2 + 1]) * step) / scale)
                }
                let rect = CGRect(x: (cx - box[0]) / scale, y: (cy - box[1]) / scale,
                                  width: (box[0] + box[2]) / scale, height: (box[1] + box[3]) / scale)
                faces.append(Face(bbox: rect, score: scores[i], kps: kps))
            }
        }
        return nonMaximumSuppression(faces)
    }

    private func nonMaximumSuppression(_ faces: [Face]) -> [Face] {
        // OpenCV-style inclusive pixel areas, as in engine.py
        func area(_ r: CGRect) -> CGFloat { (r.width + 1) * (r.height + 1) }
        var kept: [Face] = []
        for face in faces.sorted(by: { $0.score > $1.score }) {
            let overlaps = kept.contains { other in
                let w = max(0, min(face.bbox.maxX, other.bbox.maxX) - max(face.bbox.minX, other.bbox.minX) + 1)
                let h = max(0, min(face.bbox.maxY, other.bbox.maxY) - max(face.bbox.minY, other.bbox.minY) + 1)
                return w * h / (area(face.bbox) + area(other.bbox) - w * h) > nmsThreshold
            }
            if !overlaps { kept.append(face) }
        }
        return kept
    }
}
