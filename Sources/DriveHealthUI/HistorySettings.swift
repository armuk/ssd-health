import DriveHealthCore
import SwiftUI

/// Shows how much history there is, and lets people delete it.
public struct HistorySettings: View {
    private let store: DriveStore
    @State private var info: HistoryInfo?
    @State private var drive: String?
    @State private var isConfirming = false
    @State private var problem: String?

    public init(store: DriveStore) { self.store = store }

    public var body: some View {
        Section("History") {
            LabeledContent("Space used", value: info.map { formatBytes(Double($0.bytes)) } ?? "–")
            LabeledContent(
                "Oldest reading", value: info?.since?.formatted(date: .abbreviated, time: .omitted) ?? "None")
            if let notice = store.historyNotice { Text(notice).foregroundStyle(.secondary) }
            if let info, !info.drives.isEmpty {
                Picker("Delete history of", selection: $drive) {
                    Text("All drives").tag(String?.none)
                    ForEach(info.drives, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                Button("Delete History…", role: .destructive) { isConfirming = true }
            }
            if let problem { Text(problem).foregroundStyle(.secondary) }
            Text("Every reading is kept for 31 days, then hourly summaries for 13 months. "
                + "Free space is saved every hour and also kept for 13 months, then once a day. "
                + "Daily summaries and events are kept until you delete them.").foregroundStyle(.secondary)
        }
        .task { await load() }
        .confirmationDialog("Delete the history of \(drive ?? "all drives")?", isPresented: $isConfirming) {
            Button("Delete History", role: .destructive) { Task { await delete() } }
        } message: {
            Text("This also deletes its events and serial number, and any backup made by an update. "
                + "It can't be undone. Connected drives start a new history within a minute.")
        }
    }

    private func load() async {
        info = await store.historyInfo()
        if let drive, info?.drives.contains(drive) != true { self.drive = nil }
    }

    private func delete() async {
        do {
            try await store.deleteHistory(of: drive)
            problem = nil
        } catch {
            problem = "The history could not be deleted: \(error.localizedDescription)"
        }
        await load()
    }
}
