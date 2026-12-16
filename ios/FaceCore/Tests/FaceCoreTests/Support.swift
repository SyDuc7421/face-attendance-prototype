import Foundation
import XCTest
@testable import FaceCore

/// Stubs HTTP: the handler returns (status, body) or throws a URLError.
final class StubProtocol: URLProtocol {
    static var handler: ((URLRequest, Data) throws -> (Int, Data))?

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { body.append(buffer, count: n) }
            stream.close()
        }
        do {
            let (status, data) = try Self.handler!(request, body)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}

func temporaryDB() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")
}

func pendingItem(_ id: String = UUID().uuidString, user: String = "A", at: Double = 1000) -> PendingAttendance {
    PendingAttendance(clientId: id, userCode: user, capturedAt: at, monoCaptured: 5, bootId: "boot",
                      similarity: 0.8, liveness: 0.9, modelVersion: 3)
}
