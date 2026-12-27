import AppKit
import SwiftUI

/// Keeps the Dock icon in step with the windows: it is there while a window is open, and gone while
/// the app runs from the menu bar alone.
@MainActor
public final class AppPresence {
    public static let showsNoticeKey = "showsStillRunningNotice"

    /// Opens the main window. SwiftUI only offers this to views, so a view has to supply it.
    private var openMainWindow: (() -> Void)?
    private weak var mainWindow: NSWindow?
    private weak var notice: NSWindow?
    private var mainWindowClosed = false
    private var isWaitingToOpen = false
    private var startsQuietly = false
    private var isQuitting = false
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [Self.showsNoticeKey: true])
    }

    // MARK: Events from the app

    /// Call before launching finishes, so that a quiet start never shows a Dock icon.
    public func willLaunch(atLogin: Bool) {
        startsQuietly = atLogin
        if atLogin { NSApp.setActivationPolicy(.accessory) }

        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: nil) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated { self?.windowWillClose(window) }
        }
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                if let window, Self.isAppWindow(window) { self?.showDockIcon() }
            }
        }
    }

    /// macOS can restore the app without its window. Someone who opened the app expects to see it.
    public func didLaunch() {
        later {
            guard !self.startsQuietly else { return }
            self.showDockIcon()
            if self.mainWindow?.isVisible != true { self.showMainWindow() }
        }
    }

    public func willQuit() { isQuitting = true }

    // MARK: Opening windows

    public func showMainWindow() {
        startsQuietly = false
        guard let openMainWindow else {
            isWaitingToOpen = true
            return
        }
        isWaitingToOpen = false
        show(openMainWindow)
    }

    /// Opens a window with `open`, and brings it and the Dock icon to the front.
    public func show(_ open: @escaping () -> Void) {
        showDockIcon()
        // The switch from the menu bar needs a moment before a window can come to the front.
        later {
            open()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func setOpener(_ open: @escaping () -> Void) {
        openMainWindow = open
        if isWaitingToOpen { showMainWindow() }
    }

    func setMainWindow(_ window: NSWindow) {
        mainWindow = window
        // At login the app belongs in the menu bar, but SwiftUI opens its window regardless.
        if startsQuietly { later { if self.startsQuietly { window.close() } } }
    }

    // MARK: Closing windows

    private func windowWillClose(_ window: NSWindow?) {
        guard let window, Self.isAppWindow(window) else { return }
        if window === mainWindow { mainWindowClosed = true }
        // The window still counts as open until this event is over.
        later { self.hideDockIconIfUnused() }
    }

    private func hideDockIconIfUnused() {
        guard !isQuitting, NSApp.activationPolicy() == .regular, !hasOpenWindow else { return }
        // Closing Settings on its own says nothing new, so only the main window brings up the notice.
        if mainWindowClosed, defaults.bool(forKey: Self.showsNoticeKey), !confirmStillRunning() {
            NSApp.terminate(nil)
            return
        }
        mainWindowClosed = false
        // The Dock icon can be clicked while the notice is up, which opens the window again.
        if !hasOpenWindow { NSApp.setActivationPolicy(.accessory) }
    }

    private var hasOpenWindow: Bool {
        NSApp.windows.contains { Self.isAppWindow($0) && $0 !== notice && ($0.isVisible || $0.isMiniaturized) }
    }

    /// Returns false when the person chooses to quit instead.
    private func confirmStillRunning() -> Bool {
        let alert = NSAlert()
        alert.messageText = "SSD Health is still running"
        alert.informativeText = "It keeps recording history and watching your drives from the menu bar. "
            + "To open it again, click its icon in the menu bar, or open SSD Health from Applications."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Quit SSD Health")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't show this message again"
        notice = alert.window
        defer { notice = nil }
        let answer = alert.runModal()
        if alert.suppressionButton?.state == .on { defaults.set(false, forKey: Self.showsNoticeKey) }
        return answer != .alertSecondButtonReturn
    }

    // MARK: Helpers

    private func showDockIcon() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }

    /// The main and Settings windows, but not alerts, save panels or the menu bar item.
    static func isAppWindow(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.titled) && !(window is NSPanel)
    }

    /// Runs after the current event. Unlike a task, this lets the rest of the app carry on while an
    /// alert is open.
    private func later(_ action: @escaping @MainActor () -> Void) {
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated(action) }
    }
}

public extension View {
    /// Lets `presence` open the main window. Use it on a view that exists while the window is closed.
    func suppliesMainWindow(id: String, to presence: AppPresence) -> some View {
        modifier(WindowSupplier(id: id, presence: presence))
    }

    /// Marks the window that holds this view as the main one.
    func isMainWindow(of presence: AppPresence) -> some View {
        background(WindowReader { presence.setMainWindow($0) })
    }
}

private struct WindowSupplier: ViewModifier {
    let id: String
    let presence: AppPresence
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { presence.setOpener { openWindow(id: id) } }
    }
}

private struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    final class Reader: NSView {
        var found: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            if let window { found?(window) }
        }
    }

    func makeNSView(context: Context) -> Reader {
        let view = Reader()
        view.found = found
        return view
    }

    func updateNSView(_ view: Reader, context: Context) {}
}
