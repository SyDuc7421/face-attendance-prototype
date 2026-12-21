import Foundation

// JSON shapes of server/mobile_api.py; keys are converted from snake_case.

public struct User: Codable, Equatable {
    public let id: Int
    public let code: String
    public let name: String
    public let hasTemplate: Bool
    /// The password was set by an admin (new account or reset): the server refuses /api/me/* until it is changed.
    public let mustChangePassword: Bool

    public init(id: Int, code: String, name: String, hasTemplate: Bool, mustChangePassword: Bool) {
        (self.id, self.code, self.name, self.hasTemplate, self.mustChangePassword) =
            (id, code, name, hasTemplate, mustChangePassword)
    }
}

public struct Session: Codable {
    public let token: String
    public let user: User
}

public struct FaceTemplate: Codable, Equatable {
    public let version: Int
    public let model: String
    public let dim: Int
    public let vectors: [String]        // base64 float32, little endian
    public let matchThreshold: Float
    public let livenessThreshold: Float
    public let cooldownSec: Double
    public let minFaceSize: Double
    public let minDetScore: Float

    public var embeddings: [[Float]] {
        vectors.compactMap { text in
            Data(base64Encoded: text).map { data in
                data.withUnsafeBytes { raw in
                    (0..<(data.count / 4)).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) }
                }
            }
        }
    }
}

public struct ServerResult: Codable, Equatable {
    public let status: String           // ok|already|mismatch|spoof|no_face|too_small
    public let liveness: Float?
    public let similarity: Float?
    public let name: String?
    public let code: String?
    public let ts: String?
    public let lastTs: String?

    public init(status: String, liveness: Float? = nil, similarity: Float? = nil, name: String? = nil,
                code: String? = nil, ts: String? = nil, lastTs: String? = nil) {
        (self.status, self.liveness, self.similarity) = (status, liveness, similarity)
        (self.name, self.code, self.ts, self.lastTs) = (name, code, ts, lastTs)
    }
}

public struct EnrollResult: Codable {
    public let ok: Bool
    public let message: String
}

/// An offline attendance waiting to be sent. `userCode` stays on the phone's side of the queue.
public struct PendingAttendance: Codable, Equatable {
    public let clientId: String
    public let userCode: String
    public let capturedAt: Double       // unix seconds, device wall clock
    public let monoCaptured: Double
    public let bootId: String
    public let similarity: Float
    public let liveness: Float
    public let modelVersion: Int
}

public struct BatchRequest: Codable {
    public let sentAt: Double
    public let monoSent: Double
    public let bootId: String
    public let items: [PendingAttendance]
}

public struct BatchResult: Codable, Equatable {
    public let clientId: String
    public let status: String           // accepted|rejected|already|duplicate
    public let reason: String?
    public let suspiciousTime: Bool

    public init(clientId: String, status: String, reason: String?, suspiciousTime: Bool) {
        (self.clientId, self.status, self.reason, self.suspiciousTime) = (clientId, status, reason, suspiciousTime)
    }
}
