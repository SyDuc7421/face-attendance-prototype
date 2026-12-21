import FaceCore
import SwiftUI

/// Forced after an admin set the password (new account or reset), or opened from the account menu.
struct ChangePasswordView: View {
    let forced: Bool
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var again = ""
    @State private var busy = false
    @State private var message = ""

    var body: some View {
        Form {
            Section {
                SecureField("Current password", text: $current).textContentType(.password)
                SecureField("New password", text: $new).textContentType(.newPassword)
                SecureField("New password again", text: $again).textContentType(.newPassword)
            } footer: {
                Text(forced
                     ? "Your admin set this password. Choose your own to continue: at least 8 characters."
                     : "At least 8 characters. Your other devices will be signed out.")
            }
            if !message.isEmpty {
                Label(message, systemImage: "exclamationmark.triangle.fill").fontWeight(.semibold)
            }
            Button("Change password", action: submit)
                .disabled(busy || current.isEmpty || new.isEmpty || again.isEmpty)
        }
        .navigationTitle(forced ? "Choose a new password" : "Change password")
        .toolbar {
            if forced {
                AccountMenu(changePassword: false)
            } else {
                Button("Cancel") { dismiss() }
            }
        }
    }

    private func submit() {
        if new != again { message = "The new passwords differ"; return }
        if !(8...72).contains(new.utf8.count) { message = "The new password must be 8-72 bytes"; return }
        busy = true
        message = ""
        Task {
            do {
                try await model.changePassword(old: current, new: new)
                if !forced { dismiss() }
            } catch APIError.unauthorized {
                model.needsLogin = true
            } catch {
                message = describe(error)
            }
            busy = false
        }
    }
}
