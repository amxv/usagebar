import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let engine: Engine
    let menu = NSMenu()    // read by --self-test
    private var item: NSStatusItem!
    private var menuOpen = false

    init(engine: Engine) { self.engine = engine; super.init() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        engine.onChange = { [weak self] in self?.render() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.engine.wake() }   // queue: .main
        }
        engine.start()
        render()
    }

    func menuWillOpen(_ menu: NSMenu) { menuOpen = true; engine.menuOpened(); buildMenu() }
    func menuDidClose(_ menu: NSMenu) { menuOpen = false }

    private func render() {
        guard let button = item?.button else { return }
        let stale = engine.usage.map { Date().timeIntervalSince($0.fetchedAt) > 1800 } ?? true
        renderStatus(button, usage: engine.usage, style: BarStyle.saved, stale: stale)
        button.imagePosition = BarStyle.saved == .bars ? .imageOnly : .noImage
        if let log = engine.log {
            DispatchQueue.main.async { log("status item \(BarStyle.saved.rawValue): '\(button.attributedTitle.string)' frame \(button.window?.frame ?? .zero)") }
        }
        if menuOpen { buildMenu() }
    }

    func buildMenu() {
        menu.removeAllItems()
        let windows = engine.usage?.windows ?? []
        for window in windows {
            let row = NSMenuItem()
            row.view = LimitRowView(limit: window)
            menu.addItem(row)
        }
        if windows.isEmpty { menu.addItem(label(engine.usage == nil ? "Waiting for usage…" : "No limits reported")) }
        menu.addItem(.separator())
        // Only shown when something is wrong: why numbers are stale or Refresh is greyed out.
        if let problem = engine.problem { menu.addItem(label(problem)) }
        let blocked = engine.blockedUntil > Date()
        let refresh = action(engine.fetching ? "Refreshing…" : "Refresh Now", key: "r") { [weak self] in self?.engine.refreshNow() }
        refresh.isEnabled = !engine.fetching && !blocked
        if let usage = engine.usage {
            refresh.toolTip = "Updated \(ago(Date().timeIntervalSince(usage.fetchedAt))) from the \(engine.source)"
        }
        menu.addItem(refresh)
        let configure = NSMenuItem(title: "Configure", action: nil, keyEquivalent: "")
        configure.submenu = configureMenu()
        menu.addItem(configure)
        menu.addItem(.separator())
        menu.addItem(action("Quit usagebar", key: "q") { NSApp.terminate(nil) })
    }

    // Configure submenu: Menu Bar Style, Start at Login and the config folder in use.
    private func configureMenu() -> NSMenu {
        let configure = NSMenu()
        configure.autoenablesItems = false
        let styles = NSMenu()
        for style in BarStyle.allCases {
            let choice = action(style.title) { [weak self] in BarStyle.saved = style; self?.render() }
            choice.state = BarStyle.saved == style ? .on : .off
            styles.addItem(choice)
        }
        let styleItem = NSMenuItem(title: "Menu Bar Style", action: nil, keyEquivalent: "")
        styleItem.submenu = styles
        configure.addItem(styleItem)
        let login = StartAtLogin.current
        let loginItem = action(login == .needsApproval ? "Start at Login (allow in System Settings…)" : "Start at Login") { [weak self] in
            self?.toggleStartAtLogin()
        }
        loginItem.state = login == .on ? .on : login == .needsApproval ? .mixed : .off
        configure.addItem(loginItem)
        configure.addItem(.separator())
        configure.addItem(label("Claude config: " + (engine.config.dir as NSString).abbreviatingWithTildeInPath))
        return configure
    }

    private func toggleStartAtLogin() {
        let before = StartAtLogin.current
        do {
            if before != .needsApproval { try StartAtLogin.set(before == .off) }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not change Start at Login"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
        if StartAtLogin.current == .needsApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    private func label(_ text: String) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private final class Box: NSObject { let run: () -> Void; init(_ run: @escaping () -> Void) { self.run = run } }
    @objc private func runAction(_ sender: NSMenuItem) { (sender.representedObject as? Box)?.run() }
    private func action(_ title: String, key: String = "", _ run: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(runAction(_:)), keyEquivalent: key)
        item.target = self
        item.representedObject = Box(run)
        return item
    }
}
