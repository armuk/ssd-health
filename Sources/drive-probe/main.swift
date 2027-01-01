import DriveHealthCore
import Foundation

func row(_ label: String, _ value: String) {
    print("  " + label.padding(toLength: 26, withPad: " ", startingAt: 0) + value)
}

func size(_ bytes: Double) -> String {
    bytes >= 1e12 ? String(format: "%.2f TB", bytes / 1e12) : String(format: "%.1f GB", bytes / 1e9)
}

func attempt<T>(_ label: String, _ body: () throws -> T) -> T? {
    do {
        return try body()
    } catch {
        row(label, "FAILED: \(error)")
        return nil
    }
}

func report(_ health: HealthLog) {
    row("Critical warning", health.criticalWarning.isEmpty
        ? "none" : String(format: "0x%02x", health.criticalWarning.rawValue))
    row("Life remaining", "\(health.lifeRemainingPercent)% (\(health.percentageUsed)% used)")
    row("Available spare",
        "\(health.availableSparePercent)% (threshold \(health.availableSpareThresholdPercent)%)")
    row("Temperature", "\(health.temperatureCelsius) °C")
    for (number, celsius) in health.sensorsCelsius.sorted(by: { $0.key < $1.key }) {
        row("  Sensor \(number)", "\(celsius) °C")
    }
    row("Time above warning temp", "\(health.warningTemperatureMinutes) min")
    row("Time above critical temp", "\(health.criticalTemperatureMinutes) min")
    row("Slowed down by heat", "\(health.heatSlowdowns) times, \(health.heatSlowdownSeconds) s in total")
    row("Total read", size(health.bytesRead))
    row("Total written", size(health.bytesWritten))
    row("Read / write commands", "\(health.hostReadCommands) / \(health.hostWriteCommands)")
    row("Controller busy", "\(health.controllerBusyMinutes) min")
    row("Power-on hours", "\(health.powerOnHours)")
    row("Power cycles", "\(health.powerCycles)")
    row("Unsafe shutdowns", "\(health.unsafeShutdowns)")
    row("Media errors", "\(health.mediaErrors)")
    row("Error log entries", "\(health.errorLogEntries)")
}

func report(_ controller: ControllerInfo) {
    row("Model", controller.model)
    row("Serial number", "hidden, ends in \(controller.serialNumber.suffix(3))")
    row("Firmware", controller.firmware)
    row("NVMe version", controller.nvmeVersion ?? "not reported")
    row("PCI vendor ID", String(format: "0x%04x", controller.pciVendorID))
    row("Warning / critical temp", [
        controller.warningTemperatureCelsius, controller.criticalTemperatureCelsius,
    ].map { $0.map { "\($0) °C" } ?? "not reported" }.joined(separator: " / "))
    row("Heat management", controller.supportsHeatManagement ? "yes" : "no")
    row("TRIM supported", controller.supportsTrim ? "yes" : "no")
    row("Self-test supported", controller.supportsSelfTest.map { $0 ? "yes" : "no" } ?? "not reported")
    row("Optional admin commands", String(format: "0x%04x", controller.optionalAdminCommands))
}

print("drive-probe: reads drive health and never writes to a drive")
print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")

let drives: [Drive]
do {
    drives = try Drive.all()
} catch {
    print("Could not list drives: \(error)")
    exit(1)
}
if drives.isEmpty { print("\nNo drives found.") }

var readable = 0
var controllers: [ControllerInfo] = []
for drive in drives {
    print("\n\(drive.model) (\(drive.bsdName ?? "no disk name"))")
    row("Connection", "\(drive.interconnect), \(drive.location)")
    row("Capacity", drive.capacityBytes.map { size(Double($0)) } ?? "unknown")

    guard drive.supportsNVMeSMART else {
        row("NVMe SMART", "not offered by macOS for this drive")
        continue
    }
    _ = attempt("NVMe SMART") {
        try drive.withSMART { connection in
            if let bytes = attempt("Drive details", connection.controllerBytes) {
                if let controller = ControllerInfo(bytes) {
                    report(controller)
                    controllers.append(controller)
                } else {
                    row("Drive details", "FAILED: the reply was empty")
                }
            }
            if let bytes = attempt("Health data", connection.healthBytes) {
                if let health = HealthLog(bytes) {
                    report(health)
                    readable += 1
                } else {
                    row("Health data", "FAILED: the reply was empty")
                }
            }
            // These feed optional features, so only whether they can be read matters for now.
            for (name, page, length) in [("Error log", 0x01, 64), ("Firmware slots", 0x03, 512),
                                         ("Self-test log", 0x06, 564)] {
                if attempt(name, { try connection.logPage(UInt8(page), length: length) }) != nil {
                    row(name, "readable")
                }
            }
        }
    }
}

// Goes online, so it only runs when asked for.
if CommandLine.arguments.contains("--firmware") {
    print("\nFirmware list:")
    do {
        let catalog = try await FirmwareCatalog.download()
        for controller in controllers where FirmwareCatalog.covers(controller) {
            row(controller.model, "\(catalog.status(model: controller.model, firmware: controller.firmware))")
        }
    } catch {
        row("Firmware list", "FAILED: \(error)")
    }
}

if let snapshots = attempt("App data", DriveSnapshot.readAll) {
    print("\nAs the app sees it:")
    for snapshot in snapshots {
        print("  \(snapshot.model)")
        row("  Verdict", snapshot.verdict.map { "\($0)" } ?? snapshot.healthProblem ?? "unknown")
        row("  PCIe link now / maximum", [snapshot.currentLink, snapshot.maximumLink]
            .map { $0?.description ?? "not reported" }.joined(separator: " / "))
        // Volume names can be personal, and this output ends up in build logs.
        if let link = snapshot.thunderboltBus.flatMap({ EnclosureLink.readAll()?[$0] }) {
            row("  Enclosure", "\(link.name), \(link.gigabitsPerSecond) Gb/s")
        }
        if let logs = attempt("  Logs", { try DriveLogs.read(drive: snapshot.id) }) ?? nil {
            row("  Self-tests recorded", logs.selfTests.map { "\($0.results.count)" } ?? "not readable")
            row("  Errors recorded", logs.errors.map { "\($0.count)" } ?? "not readable")
        }
        row("  Volumes", snapshot.volumes.map {
            "\($0.fileSystem), \(size(Double($0.freeBytes))) free of \(size(Double($0.totalBytes)))"
        }.joined(separator: "; "))
    }
}

let interval = 3.0
print("\nMeasuring activity for \(Int(interval)) seconds...")
let before = drives.map { $0.ioCounters() }
try await Task.sleep(for: .seconds(interval))
for (drive, before) in zip(drives, before) {
    guard let before, let after = drive.ioCounters() else {
        row(drive.model, "no activity counters")
        continue
    }
    func rate(_ key: KeyPath<IOCounters, UInt64>) -> Double {
        // Counters restart if the drive is reattached.
        after[keyPath: key] < before[keyPath: key]
            ? 0 : Double(after[keyPath: key] - before[keyPath: key]) / interval
    }
    print("  \(drive.model)")
    row("  Read", String(format: "%.1f MB/s, %.0f IOPS", rate(\.bytesRead) / 1e6, rate(\.reads)))
    row("  Write",
        String(format: "%.1f MB/s, %.0f IOPS", rate(\.bytesWritten) / 1e6, rate(\.writes)))
}

print("\nHealth data was readable on \(readable) of \(drives.count) drives.")
