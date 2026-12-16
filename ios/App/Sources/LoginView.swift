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
                    TextField("http://ten-may.local:8000", text: $model.serverURL)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section {
                    TextField("Mã", text: $code).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if creating { TextField("Họ tên", text: $name) }
                    SecureField("Mật khẩu", text: $password)
                } footer: {
                    Text(message).foregroundStyle(.red)
                }
                Button(creating ? "Tạo tài khoản" : "Đăng nhập", action: submit)
                    .disabled(busy || code.isEmpty || password.isEmpty || (creating && name.isEmpty))
                Button(creating ? "Đã có tài khoản" : "Tạo tài khoản mới") { creating.toggle(); message = "" }
            }
            .navigationTitle(model.needsLogin ? "Đăng nhập lại" : "Điểm danh")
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
    case .unauthorized: return "Sai mã hoặc mật khẩu"
    case .offline: return "Không kết nối được server"
    case .noTemplate: return "Chưa có mẫu khuôn mặt"
    case .server(_, let detail): return detail
    case nil: return error.localizedDescription
    }
}
