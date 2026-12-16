import CoreGraphics
import Foundation
import ImageIO

/// 8-bit interleaved BGR, the layout server/engine.py (OpenCV) works on.
public struct BGRImage {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height * 3)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public init(cgImage: CGImage) {
        let w = cgImage.width, h = cgImage.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        rgba.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                    bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var bgr = [UInt8](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            bgr[i * 3] = rgba[i * 4 + 2]
            bgr[i * 3 + 1] = rgba[i * 4 + 1]
            bgr[i * 3 + 2] = rgba[i * 4]
        }
        self.init(width: w, height: h, pixels: bgr)
    }

    /// Decodes a file, applying its EXIF orientation.
    public init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url))
    }

    public init(data: Data) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: max(w, h),
              ] as CFDictionary)
        else { throw ModelError(description: "unreadable image") }
        self.init(cgImage: image)
    }

    /// Bilinear resize with OpenCV's pixel-centre convention (cv2.INTER_LINEAR).
    func resized(to newWidth: Int, _ newHeight: Int) -> BGRImage {
        var out = [UInt8](repeating: 0, count: newWidth * newHeight * 3)
        let sx = Float(width) / Float(newWidth), sy = Float(height) / Float(newHeight)
        for y in 0..<newHeight {
            let fy = min(max((Float(y) + 0.5) * sy - 0.5, 0), Float(height - 1))
            let y0 = Int(fy), y1 = min(y0 + 1, height - 1), dy = fy - Float(y0)
            for x in 0..<newWidth {
                let fx = min(max((Float(x) + 0.5) * sx - 0.5, 0), Float(width - 1))
                let x0 = Int(fx), x1 = min(x0 + 1, width - 1), dx = fx - Float(x0)
                for c in 0..<3 {
                    let top = Float(pixels[(y0 * width + x0) * 3 + c]) * (1 - dx)
                        + Float(pixels[(y0 * width + x1) * 3 + c]) * dx
                    let bottom = Float(pixels[(y1 * width + x0) * 3 + c]) * (1 - dx)
                        + Float(pixels[(y1 * width + x1) * 3 + c]) * dx
                    out[(y * newWidth + x) * 3 + c] = UInt8((top * (1 - dy) + bottom * dy).rounded())
                }
            }
        }
        return BGRImage(width: newWidth, height: newHeight, pixels: out)
    }

    /// Planar float tensor, `(value - mean) * scale`, optionally swapping to RGB.
    func tensor(mean: Float, scale: Float, rgb: Bool) -> [Float] {
        let n = width * height
        var out = [Float](repeating: 0, count: n * 3)
        for c in 0..<3 {
            let source = rgb ? 2 - c : c
            for i in 0..<n {
                out[c * n + i] = (Float(pixels[i * 3 + source]) - mean) * scale
            }
        }
        return out
    }
}
