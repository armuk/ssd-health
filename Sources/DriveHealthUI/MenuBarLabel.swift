import DriveHealthCore
import SwiftUI

/// The menu bar item: a drive icon, or a warning if any drive has a problem, and a temperature.
public struct MenuBarLabel: View {
    public static let showsTemperatureKey = "menuBarTemperature"

    private let drives: [DriveSnapshot]
    private let hasStopped: Bool
    @AppStorage(MenuBarLabel.showsTemperatureKey) private var showsTemperature = true
    @AppStorage(TemperatureUnit.key) private var unit = TemperatureUnit.celsius

    /// `hasStopped` means that the drives are no longer giving readings.
    public init(drives: [DriveSnapshot], hasStopped: Bool = false) {
        self.drives = drives
        self.hasStopped = hasStopped
    }

    public var body: some View {
        Image(systemName: Self.symbol(for: drives, hasStopped: hasStopped)).accessibilityLabel("SSD Health")
        if showsTemperature, !hasStopped, let celsius = Self.temperature(of: drives) {
            Text(unit.format(celsius))
        }
    }

    static func symbol(for drives: [DriveSnapshot], hasStopped: Bool = false) -> String {
        hasStopped || drives.contains { $0.verdict?.issues.isEmpty == false }
            ? "exclamationmark.triangle.fill" : "externaldrive"
    }

    /// External drives come first in the list, so this is the external drive when there is one.
    static func temperature(of drives: [DriveSnapshot]) -> Int? {
        drives.lazy.compactMap(\.health).first?.temperatureCelsius
    }
}
