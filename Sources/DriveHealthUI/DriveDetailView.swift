import DriveHealthCore
import SwiftUI

struct DriveDetailView: View {
    let drive: DriveSnapshot
    var firmware: FirmwareNotice?
    var enclosure: EnclosureStatus?
    var endurance: Endurance?
    /// Days until a volume is full, by its permanent ID.
    var spaceForecasts: [String: Double] = [:]
    /// The percentage of free space below which a volume counts as nearly full.
    @AppStorage(AlertSettings.spaceLimitKey) private var spaceLimit = 10
    @AppStorage(TemperatureUnit.key) private var unit = TemperatureUnit.celsius

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            verdict
            if let enclosure, enclosure.isSlow { slowLinkPanel(enclosure) }
            if let firmware, firmware.isUpdate { firmwarePanel(firmware) }
            if let health = drive.health {
                HStack(spacing: 12) {
                    lifeTile(health)
                    temperatureTile(health)
                    Tile(title: "Data written") {
                        BigValue(formatBytes(health.bytesWritten))
                        Text("\(formatBytes(health.bytesRead)) read").foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if let endurance { endurancePanel(endurance) }
            if !drive.volumes.isEmpty { volumes }
            if let firmware, !firmware.isUpdate { firmwarePanel(firmware) }
            HStack(alignment: .top, spacing: 12) {
                if let health = drive.health {
                    FactList(title: "Health statistics", facts: healthFacts(health))
                }
                FactList(title: "Drive details", facts: driveFacts)
            }
        }
        .detailLayout()
    }

    private var verdict: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: drive.verdict.symbol).foregroundStyle(drive.verdict.color)
            VStack(alignment: .leading, spacing: 4) {
                Text(drive.verdict.title).fontWeight(.semibold)
                ForEach(drive.verdict?.issues.map(\.message) ?? [drive.healthProblem].compactMap { $0 }, id: \.self) {
                    Text($0).font(.body).foregroundStyle(.secondary)
                }
            }
        }
        .font(.title2)
    }

    private func lifeTile(_ health: HealthLog) -> some View {
        Tile(title: "Life remaining") {
            BigValue("\(health.lifeRemainingPercent)%")
            Bar(fraction: Double(health.lifeRemainingPercent) / 100,
                color: health.lifeRemainingPercent <= 10 ? .orange : .green)
        }
    }

    private func temperatureTile(_ health: HealthLog) -> some View {
        Tile(title: "Temperature") {
            BigValue(unit.format(health.temperatureCelsius))
            if let limit = drive.controller?.warningTemperatureCelsius {
                Text("Warning at \(unit.format(limit))").foregroundStyle(.secondary)
            }
        }
    }

    private func slowLinkPanel(_ enclosure: EnclosureStatus) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("Slow enclosure connection").font(.headline)
                Text(enclosure.warning).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .panel()
    }

    private func endurancePanel(_ endurance: Endurance) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Estimated time left").font(.headline)
                Spacer()
                if let left = endurance.timeLeftText { Text(left).fontWeight(.semibold) }
            }
            Bar(fraction: endurance.usedFraction, color: .blue)
            Text(endurance.usedText)
            Text(endurance.paceText).foregroundStyle(.secondary)
            Text(endurance.explanation).font(.caption).foregroundStyle(.secondary)
        }
        .panel()
    }

    /// An update goes near the top. Anything else is background information.
    private func firmwarePanel(_ notice: FirmwareNotice) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: notice.isUpdate ? "arrow.down.circle.fill" : "info.circle")
                .foregroundStyle(notice.isUpdate ? Color.blue : .secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(notice.title).font(.headline)
                Text(notice.detail).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let checked = notice.checked {
                    Text("Checked \(checked.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .panel()
    }

    private var volumes: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Volumes").font(.headline)
            ForEach(drive.volumes) { volume in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(volume.name)
                        Text(volume.fileSystem).foregroundStyle(.secondary)
                        Spacer()
                        Text("\(formatBytes(Double(volume.freeBytes))) free of \(formatBytes(Double(volume.totalBytes)))")
                            .foregroundStyle(.secondary)
                    }
                    Bar(fraction: volume.totalBytes > 0
                        ? 1 - Double(volume.freeBytes) / Double(volume.totalBytes) : 0, color: isNearlyFull(volume) ? .orange : .blue)
                }
            }
            ForEach(SpacePool.pools(of: drive.volumes)) { pool in
                if let days = spaceForecasts[pool.id] {
                    Text("\(pool.name) will be full in \(spaceLeftText(days: days)) at the recent pace.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .panel()
    }

    private func isNearlyFull(_ volume: Volume) -> Bool {
        !volume.isReadOnly && volume.totalBytes > 0
            && Double(volume.freeBytes) / Double(volume.totalBytes) * 100 < Double(spaceLimit)
    }

    private func healthFacts(_ health: HealthLog) -> [Fact] {
        var facts = [
            Fact("Available spare", "\(health.availableSparePercent)%"),
            Fact("Spare threshold", "\(health.availableSpareThresholdPercent)%"),
            Fact("Power-on hours", health.powerOnHours.formatted()),
            Fact("Power cycles", health.powerCycles.formatted()),
            Fact("Unsafe shutdowns", health.unsafeShutdowns.formatted()),
            Fact("Media errors", health.mediaErrors.formatted()),
            Fact("Error log entries", health.errorLogEntries.formatted()),
            Fact("Read commands", health.hostReadCommands.formatted()),
            Fact("Write commands", health.hostWriteCommands.formatted()),
            Fact("Controller busy", formatMinutes(health.controllerBusyMinutes)),
            Fact("Time above warning temperature", formatMinutes(health.warningTemperatureMinutes)),
            Fact("Time above critical temperature", formatMinutes(health.criticalTemperatureMinutes)),
        ]
        if drive.controller?.supportsHeatManagement == true || health.heatSlowdowns > 0 {
            facts.append(Fact("Slowed down by heat", slowdownText(health)))
        }
        for (number, celsius) in health.sensorsCelsius.sorted(by: { $0.key < $1.key }) {
            facts.append(Fact("Temperature sensor \(number)", unit.format(celsius)))
        }
        return facts
    }

    private func slowdownText(_ health: HealthLog) -> String {
        guard health.heatSlowdowns > 0 else { return "Never" }
        let times = health.heatSlowdowns == 1 ? "Once" : "\(health.heatSlowdowns.formatted()) times"
        return "\(times), \(formatMinutes((health.heatSlowdownSeconds + 59) / 60))"
    }

    private var driveFacts: [Fact] {
        var facts = [Fact("Model", drive.controller?.model ?? drive.model)]
        if let controller = drive.controller {
            facts.append(Fact("Serial number", controller.serialNumber))
            facts.append(Fact("Firmware", controller.firmware))
        }
        if let capacity = drive.capacityBytes {
            facts.append(Fact("Capacity", formatBytes(Double(capacity))))
        }
        facts.append(Fact(
            "Connection", "\(drive.interconnect), \(drive.isExternal ? "external" : "internal")"))
        if let enclosure {
            facts.append(Fact("Enclosure", enclosure.link.name))
            facts.append(Fact("Enclosure link speed", "\(enclosure.link.gigabitsPerSecond) Gb/s"))
        }
        if let link = drive.currentLink { facts.append(Fact("Drive link speed", link.description)) }
        if let link = drive.maximumLink { facts.append(Fact("Fastest supported", link.description)) }
        if let controller = drive.controller {
            if let version = controller.nvmeVersion { facts.append(Fact("NVMe version", version)) }
            facts.append(Fact("TRIM", controller.supportsTrim ? "Supported" : "Not supported"))
            facts.append(Fact(
                "Self-test",
                controller.supportsSelfTest.map { $0 ? "Supported" : "Not supported" } ?? "Not reported"))
            if let limit = controller.criticalTemperatureCelsius {
                facts.append(Fact("Critical temperature", unit.format(limit)))
            }
        }
        if let name = drive.bsdName { facts.append(Fact("Disk name", name)) }
        return facts
    }
}

struct Fact: Identifiable {
    let label: String
    let value: String
    var id: String { label }

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
}

private struct FactList: View {
    let title: String
    let facts: [Fact]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            ForEach(facts) { fact in
                HStack(alignment: .firstTextBaseline) {
                    Text(fact.label).foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    Text(fact.value).monospacedDigit().multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
            }
        }
        .panel()
    }
}

private struct Tile<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content
            Spacer(minLength: 0)
        }
        .panel()
    }
}

private struct BigValue: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.6)
    }
}

private struct Bar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(.quaternary)
            Capsule().fill(color).frame(width: geometry.size.width * min(max(fraction, 0), 1))
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

extension View {
    func detailLayout() -> some View {
        padding(20).frame(maxWidth: 900, alignment: .leading).frame(maxWidth: .infinity)
    }

    func panel() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }
}
