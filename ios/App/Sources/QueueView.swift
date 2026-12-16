import FaceCore
import SwiftUI

/// Offline entries: still waiting, or the server's answer (including why one was rejected).
struct QueueView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List {
            Section {
                StatusBar()
                Button("Gửi ngay") { Task { await model.sync() } }.disabled(model.pendingCount == 0)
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
        .navigationTitle("Lượt offline")
        .onAppear { model.reload() }
    }

    private func label(_ entry: HistoryEntry) -> String {
        switch entry.status {
        case nil: return "Đang chờ gửi"
        case "accepted": return "Đã được ghi nhận"
        case "already", "duplicate": return "Trùng với lượt đã ghi"
        default: return "Bị từ chối: \(reasonText(entry.reason ?? ""))"
        }
    }
}
