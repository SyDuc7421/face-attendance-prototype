import FaceCore
import SwiftUI

struct AttendanceView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var camera = CameraController()
    @State private var result = "Nhìn vào camera rồi nhấn Điểm danh"
    @State private var tint = Color.primary
    @State private var busy = false
    @State private var cameraReady = false      // without frames a check-in would wait forever

    var body: some View {
        VStack(spacing: 16) {
            StatusBar()
            CameraPreview(session: camera.session)
                .aspectRatio(3 / 4, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 24))
            Text(result).font(.headline).foregroundStyle(tint).multilineTextAlignment(.center)
            Button("Điểm danh") { busy = true }
                .buttonStyle(.borderedProminent)
                .disabled(busy || !cameraReady)
        }
        .padding()
        .navigationTitle("Điểm danh")
        .toolbar { SignOutButton() }
        .task {
            do {
                try await camera.start()
                cameraReady = true
            } catch {
                show(describe(error), .red)
            }
        }
        .task(id: busy) { if busy { await checkIn(); busy = false } }
        .onDisappear { camera.stop() }
    }

    private func show(_ text: String, _ color: Color) {
        (result, tint) = (text, color)
    }

    private func checkIn() async {
        show("Đang kiểm tra…", .primary)
        for await frame in camera.frames() {
            do {
                let outcome = try await model.checkIn(frame)
                present(outcome)
            } catch APIError.unauthorized {
                model.needsLogin = true
            } catch {
                show(describe(error), .red)
            }
            return
        }
    }

    private func present(_ outcome: Outcome) {
        switch outcome {
        case .online(let server):
            switch server.status {
            case "ok": show("Đã điểm danh: \(server.name ?? "")", .green)
            case "already": show("Bạn đã điểm danh gần đây", .orange)
            default: show(reasonText(server.status), .red)
            }
        case .queued:
            show("Đã ghi trên máy, sẽ gửi khi có mạng", .orange)
        case .rejected(let reason):
            switch reason {
            case .noFace: show(reasonText("no_face"), .red)
            case .multipleFaces: show("Chỉ một người trong khung hình", .red)
            case .tooSmall: show(reasonText("too_small"), .red)
            case .blurry: show("Ảnh bị mờ, giữ máy chắc hơn", .red)
            case .spoof: show(reasonText("spoof"), .red)
            case .mismatch: show(reasonText("mismatch"), .red)
            case .cooldown: show("Bạn đã điểm danh gần đây", .orange)
            case .noTemplate: show("Chưa tải được mẫu khuôn mặt, cần kết nối mạng một lần", .red)
            }
        }
    }
}

/// Text for the server's status / reason codes.
func reasonText(_ code: String) -> String {
    switch code {
    case "no_face": return "Không thấy khuôn mặt"
    case "too_small": return "Lại gần camera hơn"
    case "spoof": return "Nghi ngờ ảnh giả"
    case "mismatch": return "Khuôn mặt không khớp"
    case "bad_image", "bad_item": return "Dữ liệu lượt này bị lỗi"
    default: return code
    }
}

struct StatusBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack {
            Circle().fill(model.online ? .green : .orange).frame(width: 10, height: 10)
            Text(model.online ? "Online" : "Offline · \(model.pendingCount) lượt chờ gửi")
            Spacer()
        }
        .font(.subheadline)
    }
}
