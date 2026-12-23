import AppKit
import CapillaryCore

@main
@MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private static let shared = App()

    static func main() {
        allowManyConnections()
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = shared
        app.run()
    }

    private let window = MainWindow()
    private var files: Files?
    private var machine: Machine?
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = menus()
        window.retry = { [weak self] in self?.start() }
        window.showLog = { [weak self] in self?.showLog(nil) }
        window.openLink = { [weak self] in self?.openLink($0) }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        start()
    }

    private func start() {
        if let machine { return machine.start() }
        do {
            let files = try self.files ?? Files()
            self.files = files
            guard try files.takeLock() else { return leaveToOtherInstance() }
            let machine = Machine(files: files)
            machine.changed = { [weak self] in self?.show($0) }
            machine.portProblemsChanged = { [weak self] in self?.window.showWarnings($0) }
            self.machine = machine
            window.show()
            machine.start()
        } catch {
            window.showFailure(error.localizedDescription)
            window.show()
        }
    }

    private func show(_ state: Machine.State) {
        switch state {
        case .starting:
            window.showProgress("Starting Capillary", "The first start takes a little longer.")
        case .running(let dashboard, let port):
            window.showDashboard(dashboard, port: port)
        case .failed(let reason):
            window.showFailure(reason)
        case .stopping, .stopped:
            window.showProgress("Stopping Capillary", "Containers get a few seconds to finish.")
        }
    }

    /// Opens a link to a published port in the default browser.
    private func openLink(_ url: URL) {
        guard let machine else { return }
        Task {
            switch await machine.follow(url) {
            case .open(let url): NSWorkspace.shared.open(url)
            case .problem(let reason): window.showAlert("This page cannot be opened", reason)
            }
        }
    }

    /// Another instance has the data disk, for example a second copy of the app.
    private func leaveToOtherInstance() {
        let me = NSRunningApplication.current
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        if let other = others.first(where: { $0 != me }) {
            other.activate()
        } else {
            let alert = NSAlert()
            alert.messageText = "Capillary is already running"
            alert.informativeText = "Another copy is using your containers and images. Quit it first, then open this one again."
            alert.runModal()
        }
        NSApp.terminate(nil)
    }

    // MARK: Closing, reopening and quitting

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { window.show() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let machine else { return .terminateNow }
        if !quitting {
            quitting = true
            Task {
                await machine.stop()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    @objc private func didWake(_ notification: Notification) {
        Task { await machine?.setClock() }
    }

    // MARK: Menus

    @objc private func showWindow(_ sender: Any?) { window.show() }
    @objc private func reload(_ sender: Any?) { window.reload() }
    @objc private func showLog(_ sender: Any?) {
        guard let log = files?.log, NSWorkspace.shared.open(log) else { return NSSound.beep() }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(reload(_:)): return window.canReload
        case #selector(showLog(_:)): return files.map { FileManager.default.fileExists(atPath: $0.log.path) } ?? false
        default: return true
        }
    }

    /// Copy, paste and the like only work in the page's fields if the menu has them.
    private func menus() -> NSMenu {
        let bar = NSMenu()

        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach { menu.addItem($0) }
            let item = NSMenuItem()
            item.submenu = menu
            bar.addItem(item)
            return menu
        }
        func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }
        /// For actions of this class, which is not in the responder chain of a closed window.
        func own(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
            let own = item(title, action, key)
            own.target = self
            return own
        }

        _ = menu("Capillary", [
            item("About Capillary", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Hide Capillary", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Capillary", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = menu("File", [item("Close Window", #selector(NSWindow.performClose(_:)), "w")])
        _ = menu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        _ = menu("View", [
            own("Reload", #selector(reload(_:)), "r"),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        NSApp.windowsMenu = menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            own("Dashboard", #selector(showWindow(_:)), "0"),
        ])
        NSApp.helpMenu = menu("Help", [own("Show Log", #selector(showLog(_:)))])
        return bar
    }
}
