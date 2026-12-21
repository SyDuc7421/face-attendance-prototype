import AVFoundation
import FaceCore
import SwiftUI

/// Guided self-enrolment: six head poses, one photo each, then the server builds both templates.
struct EnrollView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var camera = CameraController()
    @State private var cue = "Enroll your face to check in"
    @State private var detail = "Six photos: straight ahead, left, right, up, down, then straight again."
    @State private var pose: Int?       // the pose being asked for
    @State private var taken = 0
    @State private var reading: PoseGuide.Reading?
    @State private var running = false
    @State private var attempt = 0

    var body: some View {
        EnrollScreen(cue: cue, detail: detail, pose: pose, taken: taken, reading: reading, running: running,
                     session: camera.session) {
            running.toggle()
            if running { attempt += 1 } else { show("Enrollment cancelled", "No photos were sent.") }
        }
        .toolbar { AccountMenu() }
        .task(id: running ? attempt : 0) { if running { await enroll() } }
        .onDisappear { running = false; camera.stop() }
    }

    private func show(_ cue: String, _ detail: String = "", pose: Int? = nil) {
        (self.cue, self.detail, self.pose) = (cue, detail, pose)
    }

    private func enroll() async {
        var guide = PoseGuide()
        var photos: [Data] = []
        (taken, reading) = (0, nil)
        do {
            try await camera.start()
            for await frame in camera.frames() {
                let pipeline = await model.pipeline.value
                let found = try await Task.detached { try pipeline.analyze(BGRImage(cgImage: frame)) }.value
                if Task.isCancelled { return }
                if found.faces > 1 { show("Only one person in the frame"); reading = nil; continue }
                let step = guide.feed(found.face, imageSize: CGSize(width: frame.width, height: frame.height))
                reading = guide.reading
                switch step {
                case .noFace: show("No face yet", "Move into the frame.")
                case .tooSmall: show("Move closer to the camera")
                case .adjust(let i): show(PoseGuide.cues[i], "Photo \(i + 1) of \(PoseGuide.cues.count)", pose: i)
                case .hold(let i): show("Hold still…", "Photo \(i + 1) of \(PoseGuide.cues.count)", pose: i)
                case .capture:
                    photos.append(frame.jpeg)
                    taken = photos.count
                case .done: break
                }
                if photos.count == PoseGuide.cues.count { break }
                try await Task.sleep(nanoseconds: 150_000_000)
            }
            if Task.isCancelled { return }
            camera.stop()
            show("Uploading photos…")
            let result = try await model.api.enroll(frames: photos)
            show(result.ok ? "Face enrolled" : "Not enrolled", result.message)
            if result.ok { await model.refreshTemplate() }
        } catch APIError.unauthorized {
            model.needsLogin = true
        } catch APIError.passwordChangeRequired {
            model.requirePasswordChange()
        } catch APIError.server(409, let message) {     // an admin enrolled this face in the meantime
            show("Already enrolled", message)
            await model.refreshTemplate()
        } catch is CancellationError {
            return      // "Cancel" or leaving the screen: keep the current message and any newer attempt
        } catch {
            show("Not enrolled", describe(error))
        }
        running = false
    }
}

struct EnrollScreen: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false
    let cue: String
    let detail: String
    let pose: Int?
    let taken: Int
    let reading: PoseGuide.Reading?
    let running: Bool
    let session: AVCaptureSession
    let toggle: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            CameraPreview(session: session)
                .background(Color.ink)
                .overlay {
                    if !running {       // covers the last camera frame
                        Color.ink.overlay { Image(systemName: "person.fill").font(.system(size: 96)).foregroundStyle(.white.opacity(0.3)) }
                    }
                }
                .overlay {
                    if running, !finished, let reading {
                        Crosshair(yaw: reading.yaw, pitch: reading.pitch).animation(.linear(duration: 0.15), value: reading)
                    }
                }
                .overlay(alignment: arrow?.edge ?? .center) {
                    if let arrow { HintArrow(symbol: arrow.symbol, nudge: reduceMotion ? .zero : arrow.nudge).id(pose).padding(16) }
                }
                .overlay { if running && taken > 0 && !reduceMotion { Flash().id(taken) } }
                .clipShape(Ellipse())
                .overlay { Ellipse().strokeBorder(finished ? Color.go : .white.opacity(0.4), lineWidth: 3) }
                .overlay { if running && !finished && !reduceMotion { Sweep() } }
                .padding(16)
                .overlay { ring }
                .aspectRatio(3 / 4, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement()
                .accessibilityLabel("Photos taken")
                .accessibilityValue("\(taken) of \(PoseGuide.cues.count)")
            VStack(spacing: 4) {
                Text(cue).font(.headline2)
                Text(detail).foregroundStyle(.secondary).lineLimit(3, reservesSpace: true)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            Button(running ? "Cancel" : "Start", action: toggle).buttonStyle(PrimaryButtonStyle())
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .navigationTitle("Enroll face")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: finished) {
            guard finished && !reduceMotion else { return }
            withAnimation(.easeOut(duration: 0.3)) { pulse = true }
            try? await Task.sleep(nanoseconds: 300_000_000)
            withAnimation(.easeOut(duration: 0.3)) { pulse = false }
        }
    }

    private var finished: Bool { taken == PoseGuide.cues.count }

    /// Sixty ticks clockwise from the top, an equal share per photo; each share fills as the head nears its pose.
    private var ring: some View {
        let share = RingTick.count / PoseGuide.cues.count
        let current = reading.map { $0.step == taken ? Int(($0.progress * Float(share)).rounded()) : 0 } ?? 0
        let lit = taken * share + (running ? current : 0)
        return ForEach(0..<RingTick.count, id: \.self) { i in
            RingTick(index: i, length: i % share == 0 ? 11 : 7)
                .stroke(i < lit ? Color.go : Color.secondary.opacity(i % share == 0 ? 0.5 : 0.3),
                        style: StrokeStyle(lineWidth: pulse ? 5 : 3, lineCap: .round))
                .shadow(color: i < lit ? .go.opacity(0.7) : .clear, radius: 3)
        }
        .padding(16)        // the edge of the preview; the ticks reach outwards from it
        .animation(.easeOut(duration: 0.16), value: lit)
    }

    /// The preview is mirrored, so the person's left is the left of the screen.
    private var arrow: (edge: Alignment, symbol: String, nudge: CGSize)? {
        switch pose {
        case 1: return (.leading, "arrow.left", CGSize(width: -8, height: 0))
        case 2: return (.trailing, "arrow.right", CGSize(width: 8, height: 0))
        case 3: return (.top, "arrow.up", CGSize(width: 0, height: -8))
        case 4: return (.bottom, "arrow.down", CGSize(width: 0, height: 8))
        default: return nil
        }
    }
}

/// One mark just outside the ellipse inscribed in the frame.
struct RingTick: Shape {
    static let count = 60
    let index: Int
    let length: CGFloat

    func path(in rect: CGRect) -> Path {
        let angle = Double(index) / Double(Self.count) * 2 * .pi - .pi / 2
        func point(_ distance: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + (rect.width / 2 + distance) * cos(angle), y: rect.midY + (rect.height / 2 + distance) * sin(angle))
        }
        return Path { path in
            path.move(to: point(5))
            path.addLine(to: point(5 + length))
        }
    }
}

/// Two lines that follow the nose. The preview is mirrored, so yaw > 0 moves left.
private struct Crosshair: View {
    let yaw: Float
    let pitch: Float

    var body: some View {
        GeometryReader { area in
            let x = CGFloat(min(max(-yaw * 2.2, -1), 1)) * area.size.width * 0.38
            let y = CGFloat(min(max(pitch * 3, -1), 1)) * area.size.height * 0.27
            line(.vertical).frame(width: 1.5).frame(maxWidth: .infinity, maxHeight: .infinity).offset(x: x)
            line(.horizontal).frame(height: 1.5).frame(maxWidth: .infinity, maxHeight: .infinity).offset(y: y)
        }
    }

    private func line(_ axis: Axis) -> LinearGradient {
        LinearGradient(colors: [.hold.opacity(0), .hold, .hold.opacity(0)],
                       startPoint: axis == .vertical ? .top : .leading, endPoint: axis == .vertical ? .bottom : .trailing)
    }
}

/// A short arc that runs around the preview while it is looking for the pose.
private struct Sweep: View {
    var body: some View {
        TimelineView(.animation) { now in
            let start = now.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.6) / 2.6
            ZStack {
                arc(from: start, to: min(start + 0.1, 1))
                if start > 0.9 { arc(from: 0, to: start - 0.9) }
            }
        }
    }

    private func arc(from start: Double, to end: Double) -> some View {
        Ellipse().inset(by: 1.5).trim(from: start, to: end).stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
    }
}

private struct HintArrow: View {
    let symbol: String
    let nudge: CGSize
    @State private var moved = false

    var body: some View {
        Image(systemName: symbol).font(.system(size: 28, weight: .heavy)).foregroundStyle(Color.ink)
            .frame(width: 56, height: 56).background(Color.marigold, in: Circle())
            .offset(moved ? nudge : .zero)
            .animation(.easeInOut(duration: 0.5).repeatForever(autoreverses: true), value: moved)
            .onAppear { moved = true }
    }
}

/// The shutter: white that fades as soon as it appears.
private struct Flash: View {
    @State private var opacity = 0.75

    var body: some View {
        Color.white.opacity(opacity).onAppear { withAnimation(.easeOut(duration: 0.28)) { opacity = 0 } }
    }
}

/// "Change password" (unless the screen is the forced change itself) and "Sign out".
struct AccountMenu: View {
    var changePassword = true
    @EnvironmentObject private var model: AppModel
    @State private var confirming = false
    @State private var changing = false

    var body: some View {
        Menu("Account") {
            if changePassword { Button("Change password") { changing = true } }
            Button("Sign out", role: .destructive) {
                if model.pendingCount > 0 { confirming = true } else { model.signOut() }
            }
        }
        .sheet(isPresented: $changing) { NavigationStack { ChangePasswordView(forced: false) } }
        .confirmationDialog("\(model.pendingCount) entries not sent yet", isPresented: $confirming, titleVisibility: .visible) {
            Button("Delete and sign out", role: .destructive) { model.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Signing out permanently deletes check-ins that have not reached the server.")
        }
    }
}
