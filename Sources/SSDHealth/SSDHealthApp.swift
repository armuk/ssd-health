import DriveHealthCore
import DriveHealthUI
import ServiceManagement
import SwiftUI

@main
struct SSDHealthApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("SSD Health", id: "main") {
            ContentView(store: delegate.store)
                .frame(minWidth: 760, minHeight: 480)
                .isMainWindow(of: delegate.presence)
                .suppliesMainWindow(id: "main", to: delegate.presence)
        }
        .defaultSize(width: 1000, height: 760)
        MenuBarExtra {
            DriveMenu(store: delegate.store, presence: delegate.presence)
        } label: {
            MenuBarLabel(drives: delegate.store.drives, hasStopped: delegate.store.watchProblem != nil)
                .suppliesMainWindow(id: "main", to: delegate.presence)
        }
        Settings { SettingsView(store: delegate.store, updates: delegate.store.updates) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = DriveStore()
    let presence = AppPresence()

    func applicationWillFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let reason = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
        presence.willLaunch(atLogin: reason == keyAELaunchedAsLogInItem)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.start()
        presence.didLaunch()
    }

    /// Runs when the Dock icon is clicked, or the app is opened again while it is running.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { presence.showMainWindow() }
        return hasVisibleWindows
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        presence.willQuit()
        return .terminateNow
    }

    /// History and alerts carry on from the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

private struct DriveMenu: View {
    let store: DriveStore
    let presence: AppPresence
    @Environment(\.openSettings) private var openSettings
    @AppStorage(TemperatureUnit.key) private var unit = TemperatureUnit.celsius

    var body: some View {
        if let problem = store.watchProblem { Text(problem) }
        ForEach(store.drives) { Text($0.summary(in: unit)) }
        ForEach(store.missing, id: \.self) { Text("\($0.model): Disconnected without being ejected") }
        Divider()
        if let version = store.updates.available {
            Button("Get Version \(version.description)…") { NSWorkspace.shared.open(AppRelease.page) }
        }
        Button("Open SSD Health") { presence.showMainWindow() }
        Button("Settings…") { presence.show { openSettings() } }
        Divider()
        Button("Quit SSD Health") { NSApp.terminate(nil) }
    }
}

private struct SettingsView: View {
    let store: DriveStore
    let updates: UpdateChecker
    @AppStorage(TemperatureUnit.key) private var unit = TemperatureUnit.celsius
    @AppStorage(AlertSettings.enabledKey) private var alertsEnabled = true
    @AppStorage(AlertSettings.temperatureLimitKey) private var temperatureLimit = 0
    @AppStorage(AlertSettings.spaceLimitKey) private var spaceLimit = 10
    @AppStorage(MenuBarLabel.showsTemperatureKey) private var showsTemperature = true
    @AppStorage(FirmwareChecker.enabledKey) private var checksFirmware = true
    @AppStorage(UpdateChecker.enabledKey) private var checksUpdates = true
    @AppStorage(AppPresence.showsNoticeKey) private var showsNotice = true
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginProblem: String?

    var body: some View {
        Form {
            Picker("Temperature", selection: $unit) {
                ForEach(TemperatureUnit.allCases, id: \.self) { Text($0.rawValue) }
            }
            Toggle("Show temperature in the menu bar", isOn: $showsTemperature)
            Toggle("Alert me about drive problems", isOn: $alertsEnabled)
            Picker("Alert me when a drive reaches", selection: $temperatureLimit) {
                Text("The drive's own limit").tag(0)
                ForEach([60, 70, 80], id: \.self) { Text(unit.format($0)).tag($0) }
            }
            .disabled(!alertsEnabled)
            Picker("Warn when free space falls below", selection: $spaceLimit) {
                Text("Never").tag(0)
                ForEach([5, 10, 15, 20], id: \.self) { Text("\($0)%").tag($0) }
            }
            Toggle("Check SANDISK for new firmware once a day", isOn: $checksFirmware)
            Toggle("Check GitHub for new versions of this app once a day", isOn: $checksUpdates)
            LabeledContent(updates.result ?? "Not checked yet") {
                if updates.available != nil {
                    Button("Open Download Page") { NSWorkspace.shared.open(AppRelease.page) }
                }
                Button("Check Now") { Task { await updates.check() } }.disabled(updates.isChecking)
            }
            Toggle("Tell me when the app stays in the menu bar", isOn: $showsNotice)
            Toggle("Open at login", isOn: $opensAtLogin)
                .onChange(of: opensAtLogin) { _, wanted in setOpensAtLogin(wanted) }
            if let loginProblem { Text(loginProblem).foregroundStyle(.secondary) }
            Text("The firmware check runs only while a SANDISK or WD drive is connected. "
                + "It downloads the same list for every model and sends no serial number or readings. "
                + "SANDISK and GitHub can see your internet address when the app checks.")
                .foregroundStyle(.secondary)
            Text("History is recorded only while SSD Health is running.").foregroundStyle(.secondary)
            HistorySettings(store: store)
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func setOpensAtLogin(_ wanted: Bool) {
        guard wanted != (SMAppService.mainApp.status == .enabled) else { return }
        do {
            if wanted { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginProblem = nil
        } catch {
            loginProblem = "This could not be changed: \(error.localizedDescription)"
            opensAtLogin = !wanted
        }
    }
}
