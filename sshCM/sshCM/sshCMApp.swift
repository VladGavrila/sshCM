import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(AppPresentation.current.activationPolicy)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MenuBarStatusItem.shared.apply(AppPresentation.current)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // Clicking the Dock icon (or relaunching) re-surfaces the hidden main window
        // instead of leaving the user with a running-but-windowless app.
        // Return false: we've handled the reopen ourselves. Returning true asks
        // AppKit/SwiftUI to also run the default behavior, which — because the
        // main window is hidden (`hasVisibleWindows == false`) — is to open a
        // window of its own alongside the one we just surfaced.
        MainWindowCloseGuard.surfaceMainWindow()
        return false
    }
}

/// Intercepts the main window's close button (and ⌘W / "Close") so it hides the
/// window instead of destroying it. Closing previously quit the app, which fought
/// with the global command palette: the palette must activate the app to receive
/// keystrokes, and activating raises whatever main window exists. Hiding on close
/// lets the user tuck the window away so the palette can float alone over other
/// apps, while keeping a single window alive that the Dock icon, the main-window
/// hotkey, and the menu-bar item can re-surface. Other `NSWindowDelegate` messages
/// are forwarded to SwiftUI's own delegate so window behavior is otherwise unchanged.
final class MainWindowCloseGuard: NSObject, NSWindowDelegate {
    /// `NSWindow.delegate` is weak, so we must retain the guards ourselves.
    private static var guards: [MainWindowCloseGuard] = []

    /// The one main window we've ever installed a guard on. Looked up here
    /// instead of re-deriving it from `NSApp.windows` at each call site:
    /// `window.canBecomeMain` can go false once the window is hidden via
    /// `orderOut` (it's not a *visible* main-capable window anymore), which
    /// made every "find the main window" lookup miss the hidden window and
    /// fall through to `MainWindowOpener.open?()`. (Back when the scene was a
    /// `WindowGroup`, each such miss created one more orphaned window; the
    /// scene is now a single-instance `Window`, so a miss is harmless, but
    /// tracking still lets us deminiaturize/unhide without a round-trip.)
    private static weak var trackedWindow: NSWindow?

    private weak var forwardingDelegate: NSWindowDelegate?

    static func install(on window: NSWindow) {
        trackedWindow = window
        guard !(window.delegate is MainWindowCloseGuard) else { return }
        let guardDelegate = MainWindowCloseGuard()
        guardDelegate.forwardingDelegate = window.delegate
        window.delegate = guardDelegate
        guards.append(guardDelegate)
    }

    /// Installs the guard on every eligible main window (skips the command
    /// palette and Settings). Settings is a titled window that can also become
    /// main; without the exclusion, a pass that runs while it's open would make
    /// it the tracked "main window" and hide-on-close it too.
    static func installOnMainWindows() {
        for window in NSApp.windows where isMainWindowCandidate(window) {
            install(on: window)
        }
    }

    private static func isMainWindowCandidate(_ window: NSWindow) -> Bool {
        guard window.canBecomeMain, !(window is CommandPalettePanel) else { return false }
        // SwiftUI's `Settings` scene window: "com_apple_SwiftUI_Settings_window".
        return window.identifier?.rawValue.contains("Settings") != true
    }

    /// The app's single main window, if one has ever been created — whether
    /// or not it's currently visible. Falls back to a fresh `NSApp.windows`
    /// scan only if nothing's been tracked yet (e.g. called before the first
    /// `ContentView.onAppear`).
    @MainActor
    static var mainWindow: NSWindow? {
        if let trackedWindow { return trackedWindow }
        return NSApp.windows.first(where: isMainWindowCandidate)
    }

    @MainActor
    static func surfaceMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let mainWindow {
            if mainWindow.isMiniaturized { mainWindow.deminiaturize(nil) }
            mainWindow.makeKeyAndOrderFront(nil)
        } else {
            MainWindowOpener.open?()
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    // Forward every other delegate message to SwiftUI's original delegate.
    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (forwardingDelegate?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if forwardingDelegate?.responds(to: aSelector) == true {
            return forwardingDelegate
        }
        return super.forwardingTarget(for: aSelector)
    }
}

@main
struct sshCMApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = ConfigStore()
    @State private var tags = TagsStore()
    @State private var reachCache = ReachabilityCache()
    @State private var bypassStore = HostKeyBypassStore()
    @State private var remoteAppsStore = RemoteAppsStore()
    @State private var zonesStore = ZonesStore()
    @State private var updater = UpdateChecker(installer: LiveUpdateInstaller())
    @State private var paletteBridge = PaletteBridge()
    @State private var hotKey = GlobalHotKey()
    @State private var mainWindowHotKey = GlobalHotKey()

    @AppStorage(KeyShortcut.StorageKey.enabled) private var hotKeyEnabled: Bool = true
    @AppStorage(KeyShortcut.StorageKey.keyCode) private var hotKeyCode: Int = KeyShortcut.defaultKeyCode
    @AppStorage(KeyShortcut.StorageKey.modifiers) private var hotKeyModifiers: Int = KeyShortcut.defaultModifiers
    @AppStorage(KeyShortcut.Definition.mainWindow.enabledKey)
    private var mainWindowHotKeyEnabled: Bool = KeyShortcut.Definition.mainWindow.defaultEnabled
    @AppStorage(KeyShortcut.Definition.mainWindow.keyCodeKey)
    private var mainWindowHotKeyCode: Int = KeyShortcut.Definition.mainWindow.defaultKeyCode
    @AppStorage(KeyShortcut.Definition.mainWindow.modifiersKey)
    private var mainWindowHotKeyModifiers: Int = KeyShortcut.Definition.mainWindow.defaultModifiers
    @AppStorage(AppPresentation.storageKey) private var presentationRaw: String = AppPresentation.dock.rawValue

    private var presentation: AppPresentation {
        AppPresentation(rawValue: presentationRaw) ?? .dock
    }

    var body: some Scene {
        // `Window`, not `WindowGroup`: a WindowGroup is a multi-window scene, so
        // every path that asks for "the main window" — `openWindow(id:)`, the
        // default Dock-reopen handling, window tabs, state restoration — is free
        // to create another one. A `Window` scene is unique by construction:
        // `openWindow(id: "main")` just brings the existing window forward.
        Window("SSH Config Manager", id: "main") {
            ContentView()
                .environment(store)
                .environment(tags)
                .environment(reachCache)
                .environment(bypassStore)
                .environment(updater)
                .environment(paletteBridge)
                .environment(remoteAppsStore)
                .environment(zonesStore)
                .onAppear {
                    store.load()
                    store.startWatching()
                    TagFavoriteMigration.runIfNeeded(store: store)
                    configurePalette()
                    hotKey.onTrigger = {
                        CommandPaletteController.shared.toggle()
                    }
                    mainWindowHotKey.onTrigger = {
                        Self.surfaceMainWindow()
                    }
                    applyHotKey()
                    applyMainWindowHotKey()
                }
                .onChange(of: hotKeyEnabled) { _, _ in applyHotKey() }
                .onChange(of: hotKeyCode) { _, _ in applyHotKey() }
                .onChange(of: hotKeyModifiers) { _, _ in applyHotKey() }
                .onChange(of: mainWindowHotKeyEnabled) { _, _ in applyMainWindowHotKey() }
                .onChange(of: mainWindowHotKeyCode) { _, _ in applyMainWindowHotKey() }
                .onChange(of: mainWindowHotKeyModifiers) { _, _ in applyMainWindowHotKey() }
                .task { updater.checkAtLaunchIfNeeded() }
                .frame(minWidth: 990, maxWidth: 1320, minHeight: 390)
        }
        .defaultSize(width: 1080, height: 720)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    Task { await updater.check(userInitiated: true) }
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Add Host…") {
                    Self.surfaceMainWindow()
                    paletteBridge.pendingAdd = true
                }
                .keyboardShortcut("n", modifiers: [.command])
            }
            CommandGroup(after: .newItem) {
                Button("Reload Config") {
                    if CommandPaletteController.shared.isPaletteVisible {
                        NotificationCenter.default.post(name: .palettePerformRefresh, object: nil)
                    } else {
                        reachCache.invalidate(hosts: activeZoneScopedHosts())
                        store.load()
                    }
                }
                .keyboardShortcut("r", modifiers: [.command])
            }
        }

        Settings {
            SettingsView()
                .environment(store)
                .environment(updater)
                .environment(tags)
                .environment(remoteAppsStore)
                .environment(zonesStore)
                .environment(reachCache)
        }
    }

    private func configurePalette() {
        let bridge = paletteBridge
        CommandPaletteController.shared.configure(.init(
            store: store,
            tagsStore: tags,
            reachCache: reachCache,
            zonesStore: zonesStore,
            onConnect: { [reachCache, bypassStore] host, user in
                let path = UserDefaults.standard.string(forKey: "defaultTerminalAppPath")
                    ?? TerminalLauncher.defaultTerminalAppPath
                do {
                    if let warning = try HostConnector.connect(
                        to: host,
                        as: user,
                        reachCache: reachCache,
                        bypassStore: bypassStore,
                        terminalAppPath: path
                    ) {
                        // The palette lives outside the SwiftUI window; surface the
                        // main window and let ContentView present the warning sheet.
                        Self.surfaceMainWindow()
                        bridge.pendingKeyWarning = warning
                    }
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "Could not open terminal"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            },
            onConnectForwarding: { [reachCache, bypassStore] host, user, local, remote in
                let path = UserDefaults.standard.string(forKey: "defaultTerminalAppPath")
                    ?? TerminalLauncher.defaultTerminalAppPath
                do {
                    if let warning = try HostConnector.connect(
                        to: host,
                        as: user,
                        localForwards: local ? host.localForwards.map(\.spec) : [],
                        remoteForwards: remote ? host.remoteForwards.map(\.spec) : [],
                        reachCache: reachCache,
                        bypassStore: bypassStore,
                        terminalAppPath: path
                    ) {
                        Self.surfaceMainWindow()
                        bridge.pendingKeyWarning = warning
                    }
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "Could not open terminal"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            },
            onConnectVNC: { host in
                guard let target = host.hostName?.trimmingCharacters(in: .whitespaces), !target.isEmpty else { return }
                let macOSAppPath = UserDefaults.standard.string(forKey: AppStorageKey.defaultMacOSVNCAppPath.rawValue)
                    ?? VNCLauncher.defaultMacOSVNCAppPath
                let remoteApp = RemoteAppsStore.resolve(name: host.remoteApp, screenSharingPath: macOSAppPath)
                do {
                    try VNCLauncher.launch(
                        toHost: target,
                        port: host.vncPort ?? 5900,
                        remoteApp: remoteApp,
                        user: host.user
                    )
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "Could not open VNC client"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            },
            onConnectSMB: { host in
                guard let target = host.hostName?.trimmingCharacters(in: .whitespaces), !target.isEmpty else { return }
                do {
                    try SMBConnector.connect(toHost: target)
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "Could not open SMB share"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            },
            onEdit: { host in
                Self.surfaceMainWindow()
                bridge.pendingEdit = host
            },
            onCopy: { host in
                guard let alias = host.aliases.first, !alias.isEmpty else { return }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString("ssh \(alias)", forType: .string)
            },
            onCopyIP: { host in
                HostClipboard.copyAddress(of: host)
            },
            onDelete: { host in
                Self.surfaceMainWindow()
                bridge.pendingDelete = host
            }
        ))
    }

    @MainActor
    private static func surfaceMainWindow() {
        MainWindowCloseGuard.surfaceMainWindow()
    }

    /// Mirrors `ContentView.activeZone` + `probeTargets`: the global ⌘R menu
    /// command lives outside ContentView's environment, so it re-derives the
    /// same "" / stale-zone → nil fallback from `@AppStorage` directly rather
    /// than sharing that view's private state.
    private func activeZoneScopedHosts() -> [SSHHost] {
        let stored = UserDefaults.standard.string(forKey: AppStorageKey.selectedZone.rawValue) ?? ""
        guard !stored.isEmpty, zonesStore.zones.contains(stored) else { return store.file.hosts }
        return store.file.hosts.filter { $0.zone == stored }
    }

    private func applyHotKey() {
        let nsFlags = NSEvent.ModifierFlags(rawValue: UInt(hotKeyModifiers))
        hotKey.reconfigure(
            enabled: hotKeyEnabled,
            keyCode: UInt32(hotKeyCode),
            modifiers: KeyShortcut.carbonModifiers(from: nsFlags)
        )
        MenuBarStatusItem.shared.refreshMenu()
    }

    private func applyMainWindowHotKey() {
        let nsFlags = NSEvent.ModifierFlags(rawValue: UInt(mainWindowHotKeyModifiers))
        mainWindowHotKey.reconfigure(
            enabled: mainWindowHotKeyEnabled,
            keyCode: UInt32(mainWindowHotKeyCode),
            modifiers: KeyShortcut.carbonModifiers(from: nsFlags)
        )
        MenuBarStatusItem.shared.refreshMenu()
    }
}
