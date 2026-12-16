import FaceCore
import SwiftUI

/// Offline entries: still waiting, or the server's answer (including why one was rejected).
struct QueueView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List {
            Section {
                StatusBar()
                if model.pendingCount > 0 {
                    Button("Send now") { Task { await model.sync() } }.fontWeight(.semibold)
                }
            } footer: {
                if !model.syncMessage.isEmpty { Text(model.syncMessage).foregroundStyle(.red) }
            }
            if model.history.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("No offline check-ins").font(.headline2)
                        Text("If the server can't be reached when you check in, the entry is saved here and sent later.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                }
            }
            ForEach(days, id: \.day) { day, entries in
                Section {
                    ForEach(entries, id: \.item.clientId, content: row)
                } header: {
                    Text(day, format: .dateTime.weekday(.wide).day().month(.wide))
                        .font(.subheadline.weight(.semibold)).textCase(nil)
                }
            }
        }
        .navigationTitle("Offline check-ins")
        .onAppear { model.reload() }
    }

    /// Newest first, as in `history`.
    private var days: [(day: Date, entries: [HistoryEntry])] {
        Dictionary(grouping: model.history) {
            Calendar.current.startOfDay(for: Date(timeIntervalSince1970: $0.item.capturedAt))
        }
        .sorted { $0.key > $1.key }
        .map { (day: $0.key, entries: $0.value) }
    }

    private func row(_ entry: HistoryEntry) -> some View {
        let (text, symbol, color) = state(entry)
        return HStack(spacing: 12) {
            Text(Date(timeIntervalSince1970: entry.item.capturedAt), format: .dateTime.hour().minute())
                .font(.clock(30))
            Spacer()
            Text(text).font(.subheadline).multilineTextAlignment(.trailing)
            Image(systemName: symbol).font(.title3)
                .symbolRenderingMode(.palette).foregroundStyle(Color.ink, color)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    private func state(_ entry: HistoryEntry) -> (String, String, Color) {
        switch entry.status {
        case nil: return ("Waiting to send", "arrow.up.circle.fill", .hold)
        case "accepted": return ("Recorded", "checkmark.circle.fill", .go)
        case "already", "duplicate": return ("Already recorded", "checkmark.circle.fill", .go)
        default: return ("Rejected: \(reasonText(entry.reason ?? ""))", "xmark.circle.fill", .stop)
        }
    }
}
