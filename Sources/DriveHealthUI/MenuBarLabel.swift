import DriveHealthCore
import SwiftUI

/// The menu bar item: a drive icon, or a warning if any drive has a problem, and a temperature.
public struct MenuBarLabel: View {
    public static let showsTemperatureKey = "menuBarTemperature"

    private let drives: [DriveSnapshot]
    @AppStorage(MenuBarLabel.showsTemperatureKey) private var showsTemperature = true
    @AppStorage(TemperatureUnit.key) private var unit = TemperatureUnit.celsius

    public init(drives: [DriveSnapshot]) {
        self.drives = drives
    }

    public var body: some View {
        Image(systemName: Self.symbol(for: drives)).accessibilityLabel("SSD Health")
        if showsTemperature, let celsius = Self.temperature(of: drives) {
            Text(unit.format(celsius))
        }
    }

    static func symbol(for drives: [DriveSnapshot]) -> String {
        drives.contains { $0.verdict?.issues.isEmpty == false }
            ? "exclamationmark.triangle.fill" : "externaldrive"
    }

    /// External drives come first in the list, so this is the external drive when there is one.
    static func temperature(of drives: [DriveSnapshot]) -> Int? {
        drives.lazy.compactMap(\.health).first?.temperatureCelsius
    }
}
