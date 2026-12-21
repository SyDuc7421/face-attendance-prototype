import AVFoundation
import FaceCore
import SwiftUI

/// What the check-in screen says. Its tone colours the whole screen, like the light on a door reader.
struct Punch: Equatable {
    enum Tone { case ready, recorded, saved, refused }

    var tone: Tone
    var title: String
    var detail: String
    var time: Date?         // nil: show the running clock

    static let ready = Punch(tone: .ready, title: "Look at the camera", detail: "Keep your face inside the corners.")
    static let checking = Punch(tone: .ready, title: "Checking…", detail: "Hold still.")

    static func refused(_ title: String, _ detail: String) -> Punch {
        Punch(tone: .refused, title: title, detail: detail)
    }

    var color: Color {
        switch tone {
        case .ready: return .marigold
        case .recorded: return .go
        case .saved: return .hold
        case .refused: return .stop
        }
    }

    /// Not by colour alone.
    var symbol: String? {
        switch tone {
        case .ready: return nil
        case .recorded: return "checkmark.circle.fill"
        case .saved: return "tray.and.arrow.down.fill"
        case .refused: return "xmark.circle.fill"
        }
    }
}

extension Punch {
    init(_ outcome: Outcome) {
        switch outcome {
        case .online(let server): self.init(server)
        case .queued:
            self.init(tone: .saved, title: "Saved on this device", detail: "It will be sent when the server can be reached.",
                      time: Date())
        case .rejected(let reason):
            switch reason {
            case .noFace: self.init(code: "no_face")
            case .multipleFaces: self = .refused("More than one face", "Only one person can be in the frame.")
            case .tooSmall: self.init(code: "too_small")
            case .blurry: self = .refused("Blurry image", "Hold still and try again.")
            case .spoof: self.init(code: "spoof")
            case .mismatch: self.init(code: "mismatch")
            case .cooldown:
                self.init(tone: .saved, title: "Already checked in", detail: "Your last check-in was a few minutes ago.")
            case .noTemplate:
                self = .refused("Can't check in offline yet", "Connect to the server once, then offline check-in will work.")
            }
        }
    }

    private init(_ server: ServerResult) {
        switch server.status {
        case "ok":
            self.init(tone: .recorded, title: "Checked in", detail: server.name ?? "", time: Self.date(server.ts) ?? Date())
        case "already":
            self.init(tone: .recorded, title: "Already checked in", detail: "This is the time of your last check-in.",
                      time: Self.date(server.lastTs))
            if time == nil { detail = "Your last check-in was a few minutes ago." }
        default: self.init(code: server.status)
        }
    }

    private init(code: String) {
        switch code {
        case "no_face": self = .refused("No face found", "Keep your face inside the corners and try again.")
        case "too_small": self = .refused("Too far away", "Move closer to the camera and try again.")
        case "spoof": self = .refused("Possible fake face", "Face the camera directly, in even light, and try again.")
        case "mismatch": self = .refused("Face does not match", "Check that you are signed in to your own account, then try again.")
        default: self = .refused("Not checked in", reasonText(code))
        }
    }

    /// The server sends its local time without a zone.
    private static func date(_ text: String?) -> Date? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return text.flatMap { format.date(from: $0) }
    }
}

struct AttendanceView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var camera = CameraController()
    @State private var punch = Punch.ready
    @State private var busy = false
    @State private var cameraReady = false      // without frames a check-in would wait forever

    var body: some View {
        CheckInScreen(punch: punch, busy: busy, enabled: cameraReady, session: camera.session) { busy = true }
            .toolbar { AccountMenu().tint(.ink) }
            .task {
                do {
                    try await camera.start()
                    cameraReady = true
                } catch {
                    punch = .refused("Camera unavailable", describe(error))
                }
            }
            .task(id: busy) { if busy { await checkIn(); busy = false } }
            .task(id: punch) {      // an old success must not look like a new one
                guard punch.tone == .recorded || punch.tone == .saved else { return }
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                if !Task.isCancelled { punch = .ready }
            }
            .onDisappear { camera.stop() }
    }

    private func checkIn() async {
        punch = .checking
        for await frame in camera.frames() {
            do {
                punch = Punch(try await model.checkIn(frame))
            } catch APIError.unauthorized {
                model.needsLogin = true
                return
            } catch APIError.passwordChangeRequired {
                model.requirePasswordChange()
                return
            } catch {
                punch = .refused("Not checked in", describe(error))
            }
            UINotificationFeedbackGenerator().notificationOccurred(punch.tone == .refused ? .error : .success)
            UIAccessibility.post(notification: .announcement, argument: "\(punch.title). \(punch.detail)")
            return
        }
    }
}

struct CheckInScreen: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let punch: Punch
    let busy: Bool
    let enabled: Bool
    let session: AVCaptureSession
    let checkIn: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 0) {
                TimelineView(.everyMinute) { now in
                    Text(punch.time ?? now.date, format: .dateTime.hour().minute())
                        .font(.clock(96)).lineLimit(1).minimumScaleFactor(0.5)
                        .accessibilityLabel(punch.time == nil ? "Current time" : "Check-in time")
                        .accessibilityValue(Text(punch.time ?? now.date, format: .dateTime.hour().minute()))
                }
                StatusBar()
            }
            CameraPreview(session: session)
                .background(Color.ink)
                .overlay {
                    Brackets()
                        .stroke(punch.color, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .padding(busy && !reduceMotion ? 44 : 24)
                }
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let symbol = punch.symbol { Image(systemName: symbol).accessibilityHidden(true) }
                    Text(punch.title)
                }
                .font(.headline2)
                Text(punch.detail).font(.body).lineLimit(2, reservesSpace: true)
            }
            .fixedSize(horizontal: false, vertical: true)
            Button("Check in", action: checkIn)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(busy || !enabled)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .frame(maxWidth: 560)                   // keeps the preview from stretching in a wide Mac window
        .frame(maxWidth: .infinity)
        .foregroundStyle(Color.ink)
        .background(punch.color.ignoresSafeArea())
        .environment(\.colorScheme, .light)     // the field colours are the same in dark mode
        .animation(.easeOut(duration: 0.25), value: punch)
        .animation(.easeOut(duration: 0.25), value: busy)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(punch.color, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.light, for: .navigationBar)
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
        Label(text, systemImage: model.online ? "wifi" : "wifi.slash")
            .font(.subheadline.weight(.medium))
    }

    private var text: String {
        let waiting = model.pendingCount > 0 ? ", \(model.pendingCount) waiting to send" : ""
        return (model.online ? "Online" : "Offline") + waiting
    }
}
