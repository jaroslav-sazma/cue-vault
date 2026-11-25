import AppKit
import SwiftUI

// Launch Services hands a double-clicked .cuevault to the running copy here, and to a copy it starts
// for the file once that copy has launched. A quit locks the vault first. The app runs only while
// there is a reason (VaultLifetime): with no window shown it quits by itself, decided again whenever
// a window closes, the app is hidden or shown again, or the vault, its password prompt or a flow
// changes — never on a timer.
final class AppDelegate: NSObject, NSApplicationDelegate {
    // Set by VaultApp.init; the adaptor makes this object before that body runs.
    static var vault: VaultController?
    // The notification center holds its delegate weakly.
    static var router: NotificationRouter?
    // SwiftUI opens scenes only through an environment action; VaultCommands hands its own over.
    private static var openMainWindow: (() -> Void)?
    // Asked for before the menus handed their action over.
    private static var mainWindowWanted = false

    private var passwordPanel: VaultPasswordPanel?
    private var observers: [any NSObjectProtocol] = []
    // Whether a window was on screen when the app was last hidden.
    private var hiddenWithWindow = false
    // Quits waiting for their lock; while one is, the lifetime decides nothing.
    private var quits = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let vault = Self.vault else { return }
        let panel = VaultPasswordPanel(vault: vault)
        passwordPanel = panel
        vault.onChange = { [weak self] in
            self?.passwordPanel?.update()
            self?.reconsider()
        }
        let center = NotificationCenter.default
        // At willClose the window is still on screen, so the decision waits for the close to finish.
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reconsider() }
        })
        observers.append(center.addObserver(forName: NSApplication.willHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hiddenWithWindow = Self.windowVisible }
        })
        for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reconsider() }
            })
        }
        panel.update()
        // A launch that opens a file may present no window, and nothing quits before the main window
        // was shown once.
        Task { @MainActor in
            if !vault.mainWindowOpen { Self.showMainWindow() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag || Self.vault?.mainWindowOpen != true { Self.showMainWindow() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        VaultNotifier.removeWaitNotice()
    }

    static func windowOpener(_ openWindow: OpenWindowAction) {
        let first = openMainWindow == nil
        openMainWindow = { openWindow(id: VaultWindow.id) }
        if first, mainWindowWanted { Task { @MainActor in showMainWindow() } }
    }

    static func showMainWindow() {
        guard let open = openMainWindow else {
            mainWindowWanted = true
            return
        }
        mainWindowWanted = false
        let app = NSApplication.shared
        app.unhide(nil)
        open()
        app.activate()
    }

    private static var windowVisible: Bool {
        NSApplication.shared.windows.contains { window in
            !(window is NSPanel) && window.styleMask.contains(.titled) && (window.isVisible || window.isMiniaturized)
        }
    }

    private func reconsider() {
        guard let vault = Self.vault, quits == 0 else { return }
        let app = NSApplication.shared
        let shown = VaultLifetime.windowShown(visible: Self.windowVisible, hidden: app.isHidden, hiddenWithWindow: hiddenWithWindow)
        switch VaultLifetime.verdict(vault.lifetime, windowShown: shown) {
        case .stay:
            break
        case .showWindow:
            Self.showMainWindow()
        case .quit:
            app.terminate(nil)
        }
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let vault = Self.vault, vault.isConfigured else { return nil }
        let menu = NSMenu()
        let state = NSMenuItem(title: vault.status.label, action: nil, keyEquivalent: "")
        state.isEnabled = false
        menu.addItem(state)
        switch vault.status.phase {
        case .locked:
            menu.addItem(item(String(localized: "Unlock Vault"), #selector(unlockVault)))
        case .unlocked:
            menu.addItem(item(String(localized: "Lock Vault"), #selector(lockVault)))
            if vault.status.inFinder { menu.addItem(item(String(localized: "Show in Finder"), #selector(showVaultInFinder))) }
        case .notConfigured, .unlocking, .locking, .working:
            break
        }
        return menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func unlockVault() {
        guard let vault = Self.vault, vault.status.phase == .locked else { return }
        Task { await VaultFileFlow.unlock(vault) }
    }

    @objc private func lockVault() {
        guard let vault = Self.vault else { return }
        Task { await VaultFileFlow.lock(vault) }
    }

    @objc private func showVaultInFinder() {
        Self.vault?.showInFinder()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let vault = Self.vault else { return }
        let files = urls.filter(\.isFileURL)
        Task {
            for url in files {
                await VaultFileFlow.take(url, from: .finder, vault: vault)
            }
        }
    }

    // The app never quits with the vault unlocked. A lock refused because a file on the disk is open
    // offers to lock anyway; content that cannot be saved anywhere keeps the app running, unless its
    // disk cannot be attached at all, when the user may quit without saving. A logout, restart or
    // shutdown locks anyway without asking, closes a session whose disk cannot be attached, and is
    // cancelled when a lock still fails, so the reply stays as quick as the lock. Saved content on a
    // disk that could not be removed lets either go ahead.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let vault = Self.vault, vault.needsLockBeforeQuit else { return .terminateNow }
        quits += 1
        vault.cancelPasswordPromptBeforeLock()
        if vault.quitIsForPowerOff(reasons: Self.quitReasons) {
            Task {
                let outcome = await vault.lockForPowerOff()
                self.answer(sender, outcome.allowsQuit)
            }
            return .terminateLater
        }
        Task { await self.quit(sender, vault: vault) }
        return .terminateLater
    }

    private func quit(_ sender: NSApplication, vault: VaultController) async {
        var lock = await vault.lockBeforeQuit()
        if case .busy(let process) = lock.outcome {
            guard Self.lockAnyway(process) else {
                answer(sender, false)
                return
            }
            lock = await vault.lockBeforeQuit(anyway: true)
        }
        switch lock.outcome {
        case .locked, .notUnlocked, .closedWithoutSaving:
            answer(sender, true)
        case .diskUnavailable(let reason):
            guard Self.quitWithoutSaving(reason) else {
                answer(sender, false)
                return
            }
            switch await vault.closeWithoutSaving() {
            case .success:
                answer(sender, true)
            case .failure(let failure):
                Self.cannotQuit(because: vault.message(for: failure))
                answer(sender, false)
            }
        case .savedDiskLeft:
            Self.quitLeavingDisk(after: lock.notice)
            answer(sender, true)
        case .busy(let process):
            Self.cannotQuit(because: VaultNotice.openFile(process))
            answer(sender, false)
        case .keptUnlocked:
            Self.cannotQuit(because: Self.reason(lock.notice))
            answer(sender, false)
        }
    }

    private func answer(_ sender: NSApplication, _ quit: Bool) {
        quits -= 1
        Self.vault?.quitAnswered(quit)
        sender.reply(toApplicationShouldTerminate: quit)
        if !quit { reconsider() }
    }

    // The quit Apple event names why it was sent; loginwindow sends it at a logout, restart or
    // shutdown. nil when the quit came with no Apple event.
    private static var quitReasons: [OSType]? {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return nil }
        let keyword = AEKeyword(kAEQuitReason)
        guard let descriptor = event.attributeDescriptor(forKeyword: keyword) ?? event.paramDescriptor(forKeyword: keyword)
        else { return [] }
        return [descriptor.enumCodeValue, descriptor.typeCodeValue]
    }

    private static func reason(_ notice: VaultNotice?) -> String {
        notice.map { [$0.text.subtitle, $0.text.body, $0.detail ?? ""].filter { !$0.isEmpty }.joined(separator: " ") }
            ?? String(localized: "It could not be locked.")
    }

    private static func lockAnyway(_ process: String?) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Files from the vault are open")
        let effect = process.map {
            String(localized: "Lock Anyway and Quit closes the vault's files for \($0), and changes not saved in \($0) are lost. Then Cue Vault quits.")
        } ?? String(localized: "Lock Anyway and Quit closes the vault's files for that app, and changes not saved in it are lost. Then Cue Vault quits.")
        alert.informativeText = String(localized: "\(VaultNotice.openFile(process)) Nothing was written yet.\n\n\(effect)")
        alert.addButton(withTitle: String(localized: "Don't Quit"))
        alert.addButton(withTitle: String(localized: "Lock Anyway and Quit")).hasDestructiveAction = true
        NSApplication.shared.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }

    private static func quitWithoutSaving(_ reason: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "The vault cannot be saved")
        alert.informativeText = String(localized: "Its disk image could not be attached again, so its changes cannot be written into the vault file.\n\n\(reason)\n\nQuit Without Saving closes the vault without them: the changes made since you unlocked it are lost, Cue Vault deletes the image, and the vault file keeps the version from before. Then Cue Vault quits.")
        alert.addButton(withTitle: String(localized: "Don't Quit"))
        alert.addButton(withTitle: String(localized: "Quit Without Saving")).hasDestructiveAction = true
        NSApplication.shared.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }

    private static func quitLeavingDisk(after notice: VaultNotice?) {
        let alert = NSAlert()
        alert.messageText = String(localized: "The vault was saved, its disk left attached")
        alert.informativeText = String(localized: "\(reason(notice))\n\nNothing is lost by quitting: your changes are saved. Cue Vault quits now and leaves that disk as it is, read-only; its next start removes it.")
        alert.addButton(withTitle: String(localized: "Quit"))
        NSApplication.shared.activate()
        alert.runModal()
    }

    private static func cannotQuit(because reason: String) {
        let alert = NSAlert()
        alert.messageText = String(localized: "The vault is still unlocked")
        alert.informativeText = String(localized: "\(reason)\n\nCue Vault does not quit while the vault cannot be saved, so that nothing in it is lost. Fix what is described above, then quit again.")
        alert.addButton(withTitle: String(localized: "Don't Quit"))
        NSApplication.shared.activate()
        alert.runModal()
    }
}

extension VaultLockOutcome {
    // The vault is still open, whatever was saved.
    var keptUnlocked: Bool {
        switch self {
        case .busy, .keptUnlocked, .savedDiskLeft, .diskUnavailable: true
        case .locked, .notUnlocked, .closedWithoutSaving: false
        }
    }

    // Nothing unsaved stays behind.
    var allowsQuit: Bool {
        switch self {
        case .locked, .notUnlocked, .savedDiskLeft, .closedWithoutSaving: true
        case .busy, .keptUnlocked, .diskUnavailable: false
        }
    }
}
