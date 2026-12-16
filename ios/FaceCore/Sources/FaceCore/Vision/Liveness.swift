import Foundation

/// MiniFASNetV2 (crop x2.7) + MiniFASNetV1SE (crop x4.0), as in server/engine.py. Class 1 = real.
struct Liveness {
    private let models: [(ORTModel, Double)]

    init(v2: ORTModel, v1se: ORTModel) { models = [(v2, 2.7), (v1se, 4.0)] }

    func score(_ image: BGRImage, face: Face) throws -> Float {
        var total: Double = 0
        for (model, scale) in models {
            let input = crop(image, face: face, scale: scale).tensor(mean: 0, scale: 1, rgb: false)
            let logits = try model.run(input, shape: [1, 3, 80, 80])[0].map(Double.init)
            let peak = logits.max()!
            let exps = logits.map { Foundation.exp($0 - peak) }
            total += exps[1] / exps.reduce(0, +)
        }
        return Float(total / Double(models.count))
    }

    private func crop(_ image: BGRImage, face: Face, scale: Double) -> BGRImage {
        let sw = Double(image.width), sh = Double(image.height)
        let x = Double(face.bbox.minX), y = Double(face.bbox.minY)
        let w = Double(face.bbox.width), h = Double(face.bbox.height)
        let k = min((sh - 1) / h, (sw - 1) / w, scale)
        let nw = w * k, nh = h * k, cx = x + w / 2, cy = y + h / 2
        var l = cx - nw / 2, t = cy - nh / 2, r = cx + nw / 2, b = cy + nh / 2
        if l < 0 { r -= l; l = 0 }
        if t < 0 { b -= t; t = 0 }
        if r > sw - 1 { l -= r - (sw - 1); r = sw - 1 }
        if b > sh - 1 { t -= b - (sh - 1); b = sh - 1 }
        let left = max(0, Int(l)), top = max(0, Int(t))
        let right = min(image.width - 1, Int(r)), bottom = min(image.height - 1, Int(b))
        let cw = right - left + 1, ch = bottom - top + 1
        var out: [UInt8] = []
        out.reserveCapacity(cw * ch * 3)
        for row in top...bottom {
            out += image.pixels[((row * image.width + left) * 3)..<((row * image.width + right + 1) * 3)]
        }
        return BGRImage(width: cw, height: ch, pixels: out).resized(to: 80, 80)
    }
}
