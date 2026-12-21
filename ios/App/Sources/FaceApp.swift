import SwiftUI

@main
struct FaceApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if model.user == nil || model.needsLogin {
                    LoginView()
                } else if model.mustChangePassword {
                    NavigationStack { ChangePasswordView(forced: true) }
                } else if model.user?.hasTemplate == false {
                    NavigationStack { EnrollView() }
                } else {
                    TabView {      // no Enroll tab: only an admin may change an enrolled face (on the web for now)
                        NavigationStack { AttendanceView() }
                            .tabItem { Label("Check in", systemImage: "faceid") }
                        NavigationStack { QueueView() }
                            .tabItem { Label("Offline", systemImage: "tray.and.arrow.up") }
                            .badge(model.pendingCount)
                    }
                }
            }
            .environmentObject(model)
            .tint(.action)
            .task {      // while in the foreground
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    if phase == .active { await model.retryPending() }
                }
            }
        }
        .onChange(of: phase) { phase in
            if phase == .active { Task { await model.refresh() } }
            if phase == .background && model.pendingCount > 0 { BackgroundSync.schedule() }
        }
        .backgroundTask(.appRefresh(BackgroundSync.identifier)) {
            await model.sync()
            if await model.pendingCount > 0 { BackgroundSync.schedule() }
        }
    }
}
