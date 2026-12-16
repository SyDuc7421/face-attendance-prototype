import Foundation

public protocol FaceAnalyzing {
    func analyze(_ image: BGRImage) throws -> FaceAnalysis
    func liveness(_ image: BGRImage, face: Face) throws -> Float
    func embed(_ image: BGRImage, face: Face) throws -> [Float]
}

extension FacePipeline: FaceAnalyzing {}

public enum Reason: Equatable {
    case noFace, multipleFaces, tooSmall, blurry, spoof, mismatch, cooldown, noTemplate
}

public enum Outcome: Equatable {
    case online(ServerResult)
    case queued(similarity: Float)
    case rejected(Reason)
}

/// One check-in: the server decides when reachable, otherwise the phone records it for a later re-check.
public actor AttendanceService {
    static let minSharpness: Float = 40     // provisional blur gate

    private let api: APIClient
    private let queue: OfflineQueue
    private let templates: TemplateStore
    private let analyzer: FaceAnalyzing
    private let userCode: String
    private let clock: DeviceClock

    public init(api: APIClient, queue: OfflineQueue, templates: TemplateStore, analyzer: FaceAnalyzing,
                userCode: String, clock: DeviceClock = .system) {
        (self.api, self.queue, self.templates) = (api, queue, templates)
        (self.analyzer, self.userCode, self.clock) = (analyzer, userCode, clock)
    }

    /// `jpeg` is the same frame as `frame`, encoded for upload.
    public func check(frame: BGRImage, jpeg: Data) async throws -> Outcome {
        let template = templates.load(userCode: userCode)
        let found = try analyzer.analyze(frame)
        guard let face = found.face else { return .rejected(.noFace) }
        if found.faces > 1 { return .rejected(.multipleFaces) }
        if face.score < template?.minDetScore ?? 0.6 || face.size < template?.minFaceSize ?? 80 {
            return .rejected(.tooSmall)
        }
        if found.sharpness < Self.minSharpness { return .rejected(.blurry) }

        do {
            return .online(try await api.attendance(frame: jpeg))
        } catch APIError.offline {
            return try offline(frame: frame, face: face, jpeg: jpeg, template: template)
        }
    }

    private func offline(frame: BGRImage, face: Face, jpeg: Data, template: FaceTemplate?) throws -> Outcome {
        guard let template else { return .rejected(.noTemplate) }
        let live = try analyzer.liveness(frame, face: face)
        if live < template.livenessThreshold { return .rejected(.spoof) }
        let vector = try analyzer.embed(frame, face: face)
        let similarity = template.embeddings.map { zip($0, vector).reduce(0) { $0 + $1.0 * $1.1 } }.max() ?? 0
        if similarity < template.matchThreshold { return .rejected(.mismatch) }

        let now = clock.now()
        let recent = try queue.history(userCode: userCode).contains {
            $0.status != "rejected" && abs(now - $0.item.capturedAt) < template.cooldownSec
        }
        if recent { return .rejected(.cooldown) }
        try queue.add(PendingAttendance(clientId: UUID().uuidString, userCode: userCode, capturedAt: now,
                                        monoCaptured: clock.monotonic(), bootId: clock.bootID(),
                                        similarity: similarity, liveness: live, modelVersion: template.version),
                      frame: jpeg)
        return .queued(similarity: similarity)
    }
}
