import DriveHealthCore
import SwiftUI

/// Shows the app's events for a drive above the drive's own logs, and keeps both up to date.
struct LogsTab: View {
    let store: DriveStore
    let drive: DriveSnapshot
    @State private var events: [HistoryEvent] = []
    @State private var result: Result<DriveLogs?, Error>?

    var body: some View {
        VStack(spacing: 0) {
            if drive.permanentID != nil { EventsView(events: events) }
            switch result {
            case nil:
                ProgressView("Reading logs…").padding(40)
            case .success(let logs?):
                LogsView(logs: logs, supportsSelfTest: drive.controller?.supportsSelfTest)
            case .success(nil):
                ContentUnavailableView(
                    "No logs", systemImage: "doc.text",
                    description: Text("macOS doesn't offer logs for this drive."))
            case .failure(let error):
                ContentUnavailableView(
                    "Can't read logs", systemImage: "exclamationmark.triangle",
                    description: Text(error.localizedDescription))
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: "\(drive.id) \(store.historyVersion)") { events = await store.events(for: drive) }
        .task(id: drive.id) {
            result = nil
            while !Task.isCancelled {
                let id = drive.id
                let latest = await Task.detached { Result { try DriveLogs.read(drive: id) } }.value
                guard !Task.isCancelled else { return }
                result = latest
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}

/// A timeline of what the app has noticed, newest first.
struct EventsView: View {
    let events: [HistoryEvent]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Events").font(.headline)
            if events.isEmpty {
                Text("Nothing has changed since SSD Health started keeping events.").foregroundStyle(.secondary)
            }
            ForEach(events) { event in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: event.symbol).foregroundStyle(event.color)
                    Text(event.message).fixedSize(horizontal: false, vertical: true)
                    if event.count > 1 { Text("\(event.count) times").foregroundStyle(.secondary) }
                    Spacer(minLength: 12)
                    Text(event.latest.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                }
            }
        }
        .panel()
        .padding([.top, .horizontal], 20)
        .frame(maxWidth: 900).frame(maxWidth: .infinity)
    }
}

private extension HistoryEvent {
    var symbol: String {
        switch kind {
        case .issue, .mediaErrors, .enclosure, .space: "exclamationmark.triangle.fill"
        case .cleared: "checkmark.circle.fill"
        case .life, .spare: "chart.line.downtrend.xyaxis"
        case .firmware: "cpu"
        case .unsafeShutdowns: "bolt.fill"
        case .errorEntries: "doc.text"
        case .dropped: "cable.connector.slash"
        case .removed: "eject"
        case .returned: "cable.connector"
        case .heat, .likelyHeat: "thermometer.high"
        }
    }

    var color: Color {
        switch kind {
        case .issue, .mediaErrors, .enclosure, .space, .dropped, .heat: .orange
        case .cleared: .green
        default: .secondary
        }
    }
}

struct LogsView: View {
    let logs: DriveLogs
    let supportsSelfTest: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            selfTests
            errors
        }
        .detailLayout()
    }

    private var selfTests: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Self-test results").font(.headline)
            if let log = logs.selfTests {
                if let percent = log.runningPercent { Text("A self-test is running: \(percent)% done.") }
                if log.results.isEmpty {
                    note("No self-tests are recorded on this drive.")
                }
                ForEach(Array(log.results.enumerated()), id: \.offset) { _, result in
                    HStack {
                        Image(systemName: result.outcome.symbol).foregroundStyle(result.outcome.color)
                        Text("\(result.kind.title): \(result.outcome.title)")
                        Spacer()
                        Text("at \(result.powerOnHours.formatted()) power-on hours").foregroundStyle(.secondary)
                    }
                }
                note("macOS has no way for an app to start a self-test. "
                    + "Tests started elsewhere, such as in SANDISK Dashboard on Windows, appear here.")
            } else {
                note(supportsSelfTest == true
                    ? "The self-test log could not be read."
                    : "This drive doesn't offer the standard NVMe self-test.")
            }
        }
        .panel()
    }

    private var errors: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Error log").font(.headline)
            if let errors = logs.errors {
                if errors.isEmpty { note("The drive has recorded no errors.") }
                ForEach(errors) { entry in
                    HStack {
                        Text(entry.message)
                        Spacer()
                        Text("Number \(entry.id.formatted())").foregroundStyle(.secondary)
                    }
                }
            } else {
                note("The error log can't be read on this drive.")
            }
        }
        .panel()
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private extension SelfTestResult.Kind {
    var title: String {
        switch self {
        case .short: "Short test"
        case .extended: "Extended test"
        case .other: "Maker's own test"
        }
    }
}

private extension SelfTestResult.Outcome {
    var title: String {
        switch self {
        case .passed: "passed"
        case .stopped: "stopped before the end"
        case .failed: "failed"
        }
    }

    var symbol: String {
        switch self {
        case .passed: "checkmark.circle.fill"
        case .stopped: "minus.circle.fill"
        case .failed: "xmark.octagon.fill"
        }
    }

    var color: Color {
        switch self {
        case .passed: .green
        case .stopped: .secondary
        case .failed: .red
        }
    }
}
