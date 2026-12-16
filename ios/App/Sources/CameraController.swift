import AVFoundation
import CoreImage
import UIKit

/// Front camera. Frames are upright, NOT mirrored (only the preview is), long side 800 px.
// @unchecked: continuation is only touched on `queue`.
final class CameraController: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    struct Unavailable: LocalizedError {
        var errorDescription: String? { "Không mở được camera. Kiểm tra quyền truy cập trong Cài đặt." }
    }

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "camera")
    private let context = CIContext()
    private var continuation: AsyncStream<CGImage>.Continuation?

    func start() async throws {
        guard await AVCaptureDevice.requestAccess(for: .video),
              let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        else { throw Unavailable() }
        if session.inputs.isEmpty {
            session.beginConfiguration()
            session.sessionPreset = .hd1280x720
            let input = try AVCaptureDeviceInput(device: device)
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddInput(input), session.canAddOutput(output) else { throw Unavailable() }
            session.addInput(input)
            session.addOutput(output)
            if let connection = output.connection(with: .video) {
                if #available(iOS 17.0, *) {
                    if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
                } else if connection.isVideoOrientationSupported {
                    connection.videoOrientation = .portrait
                }
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
            session.commitConfiguration()
        }
        queue.async { self.session.startRunning() }
    }

    func stop() {
        queue.async { self.session.stopRunning() }
    }

    /// Latest frame only; a slow consumer skips frames instead of lagging behind.
    func frames() -> AsyncStream<CGImage> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            queue.async { self.continuation = continuation }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let continuation, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let image = CIImage(cvPixelBuffer: buffer)
        let scale = min(1, 800 / max(image.extent.width, image.extent.height))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        if let frame = context.createCGImage(small, from: small.extent) { continuation.yield(frame) }
    }
}

extension CGImage {
    var jpeg: Data { UIImage(cgImage: self).jpegData(compressionQuality: 0.9) ?? Data() }
}
