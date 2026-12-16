import SwiftUI

@main
struct FaceApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            Group {
                if model.user == nil || model.needsLogin {
                    LoginView()
                } else if model.user?.hasTemplate == false {
                    NavigationStack { EnrollView() }
                } else {
                    TabView {
                        NavigationStack { EnrollView() }
                            .tabItem { Label("Đăng ký", systemImage: "person.crop.circle.badge.plus") }
                    }
                }
            }
            .environmentObject(model)
        }
    }
}
