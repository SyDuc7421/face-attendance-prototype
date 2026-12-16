import FaceCore
import SwiftUI

struct LoginView: View {
    @EnvironmentObject private var model: AppModel
    @State private var code = ""
    @State private var name = ""
    @State private var password = ""
    @State private var creating = false
    @State private var busy = false
    @State private var message = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    TextField("http://your-mac.local:8000", text: $model.serverURL)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section {
                    TextField("Username", text: $code).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if creating { TextField("Full name", text: $name) }
                    SecureField("Password", text: $password)
                } footer: {
                    if message.isEmpty && creating {
                        Text("Username: 3-32 characters, letters, numbers, . _ -")
                    } else {
                        Text(message).foregroundStyle(.red)
                    }
                }
                Button(creating ? "Create account" : "Sign in", action: submit)
                    .disabled(busy || code.isEmpty || password.isEmpty || (creating && name.isEmpty))
                Button(creating ? "I have an account" : "Create a new account") { creating.toggle(); message = "" }
            }
            .navigationTitle(model.needsLogin ? "Sign in again" : "Face check-in")
        }
    }

    private func submit() {
        busy = true
        message = ""
        Task {
            do {
                try await model.signIn(code: code, name: creating ? name : nil, password: password)
            } catch {
                message = describe(error)
            }
            busy = false
        }
    }
}

func describe(_ error: Error) -> String {
    switch error as? APIError {
    case .unauthorized: return "Wrong username or password"
    case .offline: return "Cannot reach the server"
    case .noTemplate: return "No face template yet"
    case .server(_, let detail): return detail
    case nil: return error.localizedDescription
    }
}
