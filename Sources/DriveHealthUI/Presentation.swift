import DriveHealthCore
import SwiftUI

public enum TemperatureUnit: String, CaseIterable, Sendable {
    case celsius = "Celsius"
    case fahrenheit = "Fahrenheit"

    public static let key = "temperatureUnit"

    func convert(_ celsius: Double) -> Double {
        self == .celsius ? celsius : celsius * 9 / 5 + 32
    }

    /// Formats a value that is already in this unit.
    func label(_ value: Double) -> String {
        "\(Int(value.rounded())) \(self == .celsius ? "°C" : "°F")"
    }

    public func format(_ celsius: Int) -> String { label(convert(Double(celsius))) }
}

extension HealthVerdict? {
    var title: String {
        switch self {
        case .healthy: "Healthy"
        case .attention: "Needs attention"
        case .critical: "Critical"
        case nil: "No health data"
        }
    }

    var symbol: String {
        switch self {
        case .healthy: "checkmark.circle.fill"
        case .attention: "exclamationmark.triangle.fill"
        case .critical: "xmark.octagon.fill"
        case nil: "questionmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .healthy: .green
        case .attention: .orange
        case .critical: .red
        case nil: .secondary
        }
    }
}

public extension DriveSnapshot {
    /// One line, as in "Example SSD: Healthy, 39 °C".
    func summary(in unit: TemperatureUnit) -> String { "\(model): \(status(in: unit))" }
}

extension DriveSnapshot {
    func status(in unit: TemperatureUnit) -> String {
        guard let health else { return verdict.title }
        return "\(verdict.title), \(unit.format(health.temperatureCelsius))"
    }
}

func formatBytes(_ bytes: Double) -> String {
    Int64(min(bytes, 9e18)).formatted(.byteCount(style: .file, spellsOutZero: false))
}

func formatMinutes(_ minutes: UInt64) -> String {
    minutes == 1 ? "1 minute" : "\(minutes.formatted()) minutes"
}

/// Rounded, because a forecast is only rough.
func spaceLeftText(days: Double) -> String {
    switch days {
    case ..<1: return "less than a day"
    case ..<14:
        let whole = Int(days.rounded())
        return "about \(whole) \(whole == 1 ? "day" : "days")"
    case ..<60: return "about \(Int((days / 7).rounded())) weeks"
    default: return "about \(Int((days / 30.4).rounded())) months"
    }
}

func formatRate(_ bytesPerSecond: Double) -> String {
    let digits = bytesPerSecond > 0 && bytesPerSecond < 1e7 ? 1 : 0
    return (bytesPerSecond / 1e6).formatted(.number.precision(.fractionLength(digits))) + " MB/s"
}
