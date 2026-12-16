import FaceCore
import SwiftUI

struct AttendanceView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var camera = CameraController()
    @State private var result = "Look at the camera, then tap Check in"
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
            Button("Check in") { busy = true }
                .buttonStyle(.borderedProminent)
                .disabled(busy || !cameraReady)
        }
        .padding()
        .navigationTitle("Check in")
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
        show("Checking…", .primary)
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
            case "ok": show("Checked in: \(server.name ?? "")", .green)
            case "already": show("You already checked in recently", .orange)
            default: show(reasonText(server.status), .red)
            }
        case .queued:
            show("Saved on this device, will be sent when online", .orange)
        case .rejected(let reason):
            switch reason {
            case .noFace: show(reasonText("no_face"), .red)
            case .multipleFaces: show("Only one person in the frame", .red)
            case .tooSmall: show(reasonText("too_small"), .red)
            case .blurry: show("Blurry image, hold still", .red)
            case .spoof: show(reasonText("spoof"), .red)
            case .mismatch: show(reasonText("mismatch"), .red)
            case .cooldown: show("You already checked in recently", .orange)
            case .noTemplate: show("No face template yet, connect to the network once", .red)
            }
        }
    }
}

/// Text for the server's status / reason codes.
func reasonText(_ code: String) -> String {
    switch code {
    case "no_face": return "No face found"
    case "too_small": return "Move closer to the camera"
    case "spoof": return "Possible fake face"
    case "mismatch": return "Face does not match"
    case "bad_image", "bad_item": return "This entry is corrupted"
    default: return code
    }
}

struct StatusBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack {
            Circle().fill(model.online ? .green : .orange).frame(width: 10, height: 10)
            Text(model.online ? "Online" : "Offline · \(model.pendingCount) waiting to send")
            Spacer()
        }
        .font(.subheadline)
    }
}
