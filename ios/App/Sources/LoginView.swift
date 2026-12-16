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
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Brackets(arm: 0.3)
                    .stroke(Color.ink, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .overlay { Image(systemName: "face.smiling").font(.system(size: 38, weight: .semibold)) }
                    .frame(width: 80, height: 80)
                    .padding(.leading, 4)       // half the stroke, so it lines up with the text
                    .padding(.top, 40)
                    .accessibilityHidden(true)
                Text(title).font(.system(.largeTitle, weight: .heavy).width(.condensed))
                    .accessibilityAddTraits(.isHeader)
                field("Username", hint: creating ? "3-32 characters: letters, numbers, . _ -" : nil) {
                    TextField("", text: $code).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textContentType(.username)
                }
                if creating {
                    field("Full name") { TextField("", text: $name).textContentType(.name) }
                }
                field("Password") {
                    SecureField("", text: $password).textContentType(creating ? .newPassword : .password)
                }
                field("Server address", hint: "For example http://your-mac.local:8000") {
                    TextField("", text: $model.serverURL)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                if !message.isEmpty {
                    Label(message, systemImage: "exclamationmark.triangle.fill").fontWeight(.semibold)
                }
                VStack(spacing: 8) {
                    Button(creating ? "Create account" : "Sign in", action: submit)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(busy || code.isEmpty || password.isEmpty || (creating && name.isEmpty))
                    Button(creating ? "I have an account" : "Create a new account") { creating.toggle(); message = "" }
                        .fontWeight(.semibold).frame(minHeight: 44)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(Color.ink)
        .background(Color.marigold.ignoresSafeArea())
        .preferredColorScheme(.light)       // ink on marigold in dark mode too
    }

    private var title: String {
        if creating { return "Create your account" }
        return model.needsLogin ? "Sign in again" : "Sign in to check in"
    }

    private func field(_ label: String, hint: String? = nil, @ViewBuilder input: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.subheadline.weight(.semibold)).accessibilityHidden(true)
            input()
                .textFieldStyle(.plain)
                .padding(.horizontal, 16)
                .frame(minHeight: 52)
                .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityLabel(label)
            if let hint { Text(hint).font(.footnote) }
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
