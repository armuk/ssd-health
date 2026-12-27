import Foundation

/// Decides when an issue is new, so that each one is announced once rather than at every reading.
public struct AlertTracker: Equatable, Sendable {
    /// A hot drive must cool by this much before it can be announced as hot again.
    static let coolingMargin = 5

    /// The issues already announced, by drive.
    public private(set) var announced: [String: Set<HealthIssue>]

    public init(announced: [String: Set<HealthIssue>] = [:]) {
        self.announced = announced
    }

    /// Returns the issues to announce now. `temperatureLimit` replaces the drive's own limit.
    public mutating func update(
        drive key: String, health: HealthLog, controller: ControllerInfo?, temperatureLimit: Int?
    ) -> [HealthIssue] {
        let limit = temperatureLimit ?? controller?.warningTemperatureCelsius
        let known = announced[key] ?? []
        var current = Set(HealthIssue.all(in: health, warningTemperature: limit))
        if known.contains(.hot), let limit,
           health.temperatureCelsius > limit - Self.coolingMargin {
            current.insert(.hot)
        }
        announced[key] = current.isEmpty ? nil : current
        return HealthIssue.allCases.filter { current.contains($0) && !known.contains($0) }
    }
}
