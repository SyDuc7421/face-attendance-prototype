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
    @State private var running = false
    @State private var attempt = 0

    var body: some View {
        EnrollScreen(cue: cue, detail: detail, pose: pose, taken: taken, running: running, session: camera.session) {
            running.toggle()
            if running { attempt += 1 } else { show("Enrollment cancelled", "No photos were sent.") }
        }
        .toolbar { SignOutButton() }
        .task(id: running ? attempt : 0) { if running { await enroll() } }
        .onDisappear { running = false; camera.stop() }
    }

    private func show(_ cue: String, _ detail: String = "", pose: Int? = nil) {
        (self.cue, self.detail, self.pose) = (cue, detail, pose)
    }

    private func enroll() async {
        var guide = PoseGuide()
        var photos: [Data] = []
        taken = 0
        do {
            try await camera.start()
            for await frame in camera.frames() {
                let pipeline = await model.pipeline.value
                let found = try await Task.detached { try pipeline.analyze(BGRImage(cgImage: frame)) }.value
                if Task.isCancelled { return }
                if found.faces > 1 { show("Only one person in the frame"); continue }
                let step = guide.feed(found.face, imageSize: CGSize(width: frame.width, height: frame.height))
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
    let cue: String
    let detail: String
    let pose: Int?
    let taken: Int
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
                .overlay(alignment: arrow?.edge ?? .center) {
                    if let arrow {
                        Image(systemName: arrow.symbol).font(.system(size: 28, weight: .heavy)).foregroundStyle(Color.ink)
                            .frame(width: 56, height: 56).background(Color.marigold, in: Circle()).padding(16)
                    }
                }
                .clipShape(Ellipse())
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
    }

    /// One segment per photo, clockwise from the top.
    private var ring: some View {
        ForEach(0..<PoseGuide.cues.count, id: \.self) { i in
            RingSegment(index: i, count: PoseGuide.cues.count)
                .stroke(i < taken ? Color.go : Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 8, lineCap: .round))
        }
        .padding(4)
        .animation(.easeOut(duration: 0.25), value: taken)
    }

    /// The preview is mirrored, so the person's left is the left of the screen.
    private var arrow: (edge: Alignment, symbol: String)? {
        switch pose {
        case 1: return (.leading, "arrow.left")
        case 2: return (.trailing, "arrow.right")
        case 3: return (.top, "arrow.up")
        case 4: return (.bottom, "arrow.down")
        default: return nil
        }
    }
}

/// Part of the ellipse inscribed in the frame.
struct RingSegment: Shape {
    let index: Int
    let count: Int

    func path(in rect: CGRect) -> Path {
        let sweep = 2 * Double.pi / Double(count), gap = 0.07
        let start = Double(index) * sweep - .pi / 2 + gap
        return Path { path in
            path.addLines((0...24).map { step in
                let angle = start + (sweep - 2 * gap) * Double(step) / 24
                return CGPoint(x: rect.midX + rect.width / 2 * cos(angle), y: rect.midY + rect.height / 2 * sin(angle))
            })
        }
    }
}

struct SignOutButton: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirming = false

    var body: some View {
        Button("Sign out") {
            if model.pendingCount > 0 { confirming = true } else { model.signOut() }
        }
        .confirmationDialog("\(model.pendingCount) entries not sent yet", isPresented: $confirming, titleVisibility: .visible) {
            Button("Delete and sign out", role: .destructive) { model.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Signing out permanently deletes check-ins that have not reached the server.")
        }
    }
}
