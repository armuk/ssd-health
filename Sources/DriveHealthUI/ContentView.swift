import DriveHealthCore
import SwiftUI

public struct ContentView: View {
    private let store: DriveStore
    @State private var selection: DriveSnapshot.ID?
    @State private var tab = Tab.overview

    private enum Tab: String, CaseIterable {
        case overview = "Overview", performance = "Performance", history = "History", logs = "Logs"
    }

    public init(store: DriveStore) {
        self.store = store
    }

    private var selectedDrive: DriveSnapshot? {
        store.drives.first { $0.id == selection } ?? store.drives.first
    }

    public var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(store.drives) { DriveRow(drive: $0) }
                if !store.missing.isEmpty {
                    Section("Disconnected") {
                        ForEach(store.missing, id: \.self) { MissingRow(drive: $0) }
                    }
                }
            }
                .navigationSplitViewColumnWidth(min: 220, ideal: 250)
        } detail: {
            if let drive = selectedDrive {
                ScrollView { detail(drive) }
                    .navigationTitle(drive.model)
                    .navigationSubtitle(
                        store.lastUpdated.map { "Updated \($0.formatted(date: .omitted, time: .standard))" } ?? "")
            } else if let problem = store.problem {
                ContentUnavailableView(
                    "Can't read drives", systemImage: "exclamationmark.triangle",
                    description: Text(problem))
            } else if store.lastUpdated == nil {
                ProgressView("Reading drives…")
            } else {
                ContentUnavailableView("No drives found", systemImage: "externaldrive")
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
            }
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await store.refresh() } }
                    .keyboardShortcut("r")
            }
        }
        .task { await store.watch() }
        .onChange(of: store.drives.map(\.id), initial: true) { _, ids in
            if !ids.contains(where: { $0 == selection }) { selection = ids.first }
        }
    }

    @ViewBuilder
    private func detail(_ drive: DriveSnapshot) -> some View {
        switch tab {
        case .overview:
            DriveDetailView(
                drive: drive, firmware: store.firmware.notice(for: drive),
                enclosure: store.enclosures[drive.id], endurance: store.endurance[drive.id],
                spaceForecasts: store.spaceForecasts)
        case .performance: PerformanceView(points: store.activity[drive.id] ?? [], now: .now)
        case .history: HistoryTab(store: store, drive: drive)
        case .logs: LogsTab(store: store, drive: drive)
        }
    }
}

/// A drive that dropped out without being ejected.
struct MissingRow: View {
    let drive: DisconnectTracker.Missing

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(drive.model).lineLimit(1)
                Text("Not ejected, gone since \(drive.since.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "externaldrive.badge.exclamationmark").foregroundStyle(.orange)
        }
        .padding(.vertical, 4)
        .selectionDisabled()
    }
}

struct DriveRow: View {
    let drive: DriveSnapshot
    @AppStorage(TemperatureUnit.key) private var unit = TemperatureUnit.celsius

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(drive.model).lineLimit(1)
                Text(drive.status(in: unit)).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: drive.isExternal ? "externaldrive" : "internaldrive")
                .foregroundStyle(drive.verdict.color)
        }
        .padding(.vertical, 4)
    }
}
