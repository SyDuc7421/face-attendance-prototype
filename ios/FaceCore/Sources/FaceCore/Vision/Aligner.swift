import CoreGraphics
import Foundation

/// 112x112 ArcFace alignment: least-squares similarity transform (Umeyama) and bilinear warp.
enum Aligner {
    static let size = 112
    static let template: [CGPoint] = [
        CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014), CGPoint(x: 56.0252, y: 71.7366),
        CGPoint(x: 41.5493, y: 92.3655), CGPoint(x: 70.7299, y: 92.2041),
    ]

    static func align(_ image: BGRImage, kps: [CGPoint]) -> BGRImage {
        let t = similarity(from: kps, to: template).inverted()     // template pixel -> source pixel
        var out = [UInt8](repeating: 0, count: size * size * 3)
        for y in 0..<size {
            for x in 0..<size {
                let p = CGPoint(x: x, y: y).applying(t)
                let x0 = Int(p.x.rounded(.down)), y0 = Int(p.y.rounded(.down))
                let dx = Float(p.x) - Float(x0), dy = Float(p.y) - Float(y0)
                for c in 0..<3 {
                    func at(_ ix: Int, _ iy: Int) -> Float {    // constant black border
                        ix >= 0 && iy >= 0 && ix < image.width && iy < image.height
                            ? Float(image.pixels[(iy * image.width + ix) * 3 + c]) : 0
                    }
                    let top = at(x0, y0) * (1 - dx) + at(x0 + 1, y0) * dx
                    let bottom = at(x0, y0 + 1) * (1 - dx) + at(x0 + 1, y0 + 1) * dx
                    out[(y * size + x) * 3 + c] = UInt8((top * (1 - dy) + bottom * dy).rounded())
                }
            }
        }
        return BGRImage(width: size, height: size, pixels: out)
    }

    static func similarity(from source: [CGPoint], to target: [CGPoint]) -> CGAffineTransform {
        func mean(_ points: [CGPoint]) -> CGPoint {
            CGPoint(x: points.map(\.x).reduce(0, +) / CGFloat(points.count),
                    y: points.map(\.y).reduce(0, +) / CGFloat(points.count))
        }
        let ms = mean(source), mt = mean(target)
        var dot: CGFloat = 0, cross: CGFloat = 0, norm: CGFloat = 0
        for (s, d) in zip(source, target) {
            let p = CGPoint(x: s.x - ms.x, y: s.y - ms.y), q = CGPoint(x: d.x - mt.x, y: d.y - mt.y)
            dot += p.x * q.x + p.y * q.y
            cross += p.x * q.y - p.y * q.x
            norm += p.x * p.x + p.y * p.y
        }
        let a = dot / norm, b = cross / norm
        return CGAffineTransform(a: a, b: b, c: -b, d: a,
                                 tx: mt.x - (a * ms.x - b * ms.y), ty: mt.y - (b * ms.x + a * ms.y))
    }
}
