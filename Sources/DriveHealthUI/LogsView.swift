import DriveHealthCore
import SwiftUI

/// Loads a drive's own logs and keeps them up to date.
struct LogsTab: View {
    let drive: DriveSnapshot
    @State private var result: Result<DriveLogs?, Error>?

    var body: some View {
        Group {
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
