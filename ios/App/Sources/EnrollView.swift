import FaceCore
import SwiftUI

/// Guided self-enrolment: six head poses, one photo each, then the server builds both templates.
struct EnrollView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var camera = CameraController()
    @State private var cue = "Tap Start to enroll your face"
    @State private var taken = 0
    @State private var running = false
    @State private var attempt = 0

    var body: some View {
        VStack(spacing: 16) {
            CameraPreview(session: camera.session)
                .aspectRatio(3 / 4, contentMode: .fit)
                .clipShape(Ellipse())
            ProgressView(value: Double(taken), total: Double(PoseGuide.cues.count))
            Text(cue).font(.headline).multilineTextAlignment(.center)
            Button(running ? "Cancel" : "Start") {
                running.toggle()
                if running { attempt += 1 } else { cue = "Cancelled" }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .navigationTitle("Enroll face")
        .toolbar { SignOutButton() }
        .task(id: running ? attempt : 0) { if running { await enroll() } }
        .onDisappear { running = false; camera.stop() }
    }

    private func enroll() async {
        var guide = PoseGuide()
        var photos: [Data] = []
        taken = 0
        do {
            try await camera.start()
            for await frame in camera.frames() {
                let pipeline = model.pipeline
                let found = try await Task.detached { try pipeline.analyze(BGRImage(cgImage: frame)) }.value
                if Task.isCancelled { return }
                if found.faces > 1 { cue = "Only one person in the frame"; continue }
                let step = guide.feed(found.face, imageSize: CGSize(width: frame.width, height: frame.height))
                switch step {
                case .noFace: cue = "No face yet, move into the frame"
                case .tooSmall: cue = "Move closer to the camera"
                case .adjust(let i): cue = "\(i + 1)/6 · \(PoseGuide.cues[i])"
                case .hold(let i): cue = "\(i + 1)/6 · \(PoseGuide.cues[i]) · hold still…"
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
            cue = "Uploading photos…"
            let result = try await model.api.enroll(frames: photos)
            cue = result.message
            if result.ok { await model.refreshTemplate() }
        } catch APIError.unauthorized {
            model.needsLogin = true
        } catch is CancellationError {
            return      // "Cancel" or leaving the screen: keep the current message and any newer attempt
        } catch {
            cue = describe(error)
        }
        running = false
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
