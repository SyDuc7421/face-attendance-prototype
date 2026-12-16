import FaceCore
import SwiftUI

/// Offline entries: still waiting, or the server's answer (including why one was rejected).
struct QueueView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List {
            Section {
                StatusBar()
                Button("Send now") { Task { await model.sync() } }.disabled(model.pendingCount == 0)
            } footer: {
                Text(model.syncMessage).foregroundStyle(.red)
            }
            ForEach(model.history, id: \.item.clientId) { entry in
                VStack(alignment: .leading) {
                    Text(Date(timeIntervalSince1970: entry.item.capturedAt), format: .dateTime)
                    Text(label(entry)).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Offline check-ins")
        .onAppear { model.reload() }
    }

    private func label(_ entry: HistoryEntry) -> String {
        switch entry.status {
        case nil: return "Waiting to send"
        case "accepted": return "Recorded"
        case "already", "duplicate": return "Duplicate of a recorded check-in"
        default: return "Rejected: \(reasonText(entry.reason ?? ""))"
        }
    }
}
