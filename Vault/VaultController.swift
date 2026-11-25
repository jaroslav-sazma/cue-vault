import AppKit
import Observation
import os

// What the windows drive. The engine does the work; this holds what views show, asks the user for the
// master password through `passwordPrompt`, and watches the screen, sleep, a switch to another user,
// a logout or shutdown and the volume's unmount only while the vault is being unlocked or is
// unlocked, its volume mounted or not.
@Observable
final class VaultController {
    private(set) var status = VaultStatus()
    // Non-nil while a flow waits for the master password; answer with submitPassword or
    // cancelPasswordPrompt.
    private(set) var passwordPrompt: VaultPasswordPrompt?
    private(set) var lastNotice: VaultNotice?
    private(set) var lastNoticeAt: Date?
    private(set) var openInFinder = VaultSettings.openInFinder
    private(set) var forceAutoLock = VaultSettings.forceAutoLock
    // False until the engine has published what it found at the start.
    private(set) var statusKnown = false
    // The sheet the main window shows; the File menu sets it too.
    var mainSheet: VaultSheet?
    // Told whenever what decides the app's lifetime or the password panel changes.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var flows = 0
    @ObservationIgnored private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var mainWindowShownOnce = false
    @ObservationIgnored private(set) var mainWindowOpen = false
    @ObservationIgnored private var noticeUnseen = false

    @ObservationIgnored private let engine: VaultEngine
    @ObservationIgnored private let screen: ScreenObserver
    @ObservationIgnored private var passwordReply: CheckedContinuation<String?, Never>?
    @ObservationIgnored private var screenListener: Int?
    @ObservationIgnored private var workspaceObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var activationObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var powerOff = VaultPowerOff()
    @ObservationIgnored private let log = Logger(subsystem: "app.cue.vault", category: "vault")

    private struct PasswordAsk: Sendable {
        var prompt: VaultPasswordPrompt
        var reply: CheckedContinuation<String?, Never>
    }

    // One stream, so a settle never overtakes the ask before it.
    private enum PasswordEvent: Sendable {
        case ask(PasswordAsk)
        case settled
    }

    init(screen: ScreenObserver, post: @escaping @Sendable (VaultNotice) -> Void) {
        self.screen = screen
        let (statuses, statusContinuation) = AsyncStream.makeStream(of: VaultStatus.self, bufferingPolicy: .bufferingNewest(1))
        let (passwordEvents, passwordContinuation) = AsyncStream.makeStream(of: PasswordEvent.self)
        let (notices, noticeContinuation) = AsyncStream.makeStream(of: VaultNotice.self)
        engine = VaultEngine(
            keys: VaultKeyStores.make(),
            askPassword: { prompt in
                await withCheckedContinuation { passwordContinuation.yield(.ask(PasswordAsk(prompt: prompt, reply: $0))) }
            },
            passwordSettled: { passwordContinuation.yield(.settled) },
            notice: { noticeContinuation.yield($0) },
            publish: { statusContinuation.yield($0) }
        )
        Task { [weak self] in
            for await status in statuses {
                self?.show(status)
            }
        }
        Task { [weak self] in
            for await event in passwordEvents {
                switch event {
                case .ask(let ask): self?.ask(ask)
                case .settled: self?.passwordSettled()
                }
            }
        }
        Task { [weak self] in
            for await notice in notices {
                guard let self else { return }
                lastNotice = notice
                lastNoticeAt = Date()
                noticeUnseen = true
                post(notice)
                onChange?()
            }
        }
    }

    var isConfigured: Bool { status.isConfigured }

    var isBusy: Bool {
        status.phase == .unlocking || status.phase == .locking || status.phase == .working
    }

    var lifetime: VaultLifetime.State {
        VaultLifetime.State(
            started: statusKnown && mainWindowShownOnce,
            unlocked: status.hasSession || status.phase == .unlocked,
            busy: isBusy,
            asking: passwordPrompt != nil,
            interacting: flows > 0,
            unseenNotice: noticeUnseen
        )
    }

    // The main window shows the last notice whenever it is open.
    func mainWindowShown() {
        mainWindowShownOnce = true
        mainWindowOpen = true
        noticeUnseen = false
    }

    func mainWindowClosed() {
        mainWindowOpen = false
    }

    // A flow the user started — its alerts, panels and the steps between them — keeps the app running.
    func during<T>(_ work: () async -> T) async -> T {
        flows += 1
        defer {
            flows -= 1
            if flows == 0 {
                let waiters = idleWaiters
                idleWaiters = []
                for waiter in waiters { waiter.resume() }
            }
            onChange?()
        }
        return await work()
    }

    // Until no flow shows an alert or a panel, so that alerts do not stack.
    private func whenIdle() async {
        guard flows > 0 else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    var needsLockBeforeQuit: Bool {
        switch status.phase {
        case .notConfigured: false
        case .locked: status.hasSession
        case .unlocking, .unlocked, .locking, .working: true
        }
    }

    func create(in folder: URL, name: String, password: String) async -> Result<Void, VaultFailure> {
        await engine.create(in: folder, name: name, password: password)
    }

    // Opening a vault this Mac has no key for: the password is asked here rather than by the engine,
    // and again while it is wrong.
    func adoptAsking(_ file: URL) async -> Result<Void, VaultFailure> {
        var retry = false
        while true {
            let prompt = VaultPasswordPrompt(reason: .adopt, fileName: file.lastPathComponent, retry: retry)
            guard let password = await requestPassword(prompt) else { return .failure(.cancelled) }
            let result = await engine.adopt(file, password: password)
            if case .failure(.wrongPassword) = result {
                retry = true
                continue
            }
            passwordSettled()
            return result
        }
    }

    func configured() async -> VaultSettings? {
        await engine.configured()
    }

    func relocate(to file: URL, checkingKey: Bool) async -> Result<Void, VaultFailure> {
        await engine.relocate(to: file, checkingKey: checkingKey)
    }

    // A second unlock only shows the volume in Finder again.
    @discardableResult
    func unlock() async -> Result<VaultUnlockOutcome, VaultFailure> {
        let result = await engine.unlock()
        switch result {
        case .success(.unlocked(let target)):
            if !screen.unlocked {
                _ = await lockAutomatically(.screenLocked)
            } else if openInFinder, let target {
                reveal(target)
            }
        case .success(.alreadyUnlocked(let target)):
            if let target { reveal(target) }
        case .failure:
            break
        }
        return result
    }

    @discardableResult
    func lock() async -> VaultLockOutcome {
        await engine.lock(.user)
    }

    // Takes the vault's disk from the apps that hold files on it.
    @discardableResult
    func lockAnyway() async -> VaultLockOutcome {
        await engine.lockAnyway(.user)
    }

    // For the app delegate's applicationShouldTerminate: a quit or a logout ends locked, anyway if
    // need be, or does not happen.
    func lockBeforeQuit(anyway: Bool = false) async -> VaultQuitLock {
        await engine.lockForQuit(force: anyway)
    }

    func quitIsForPowerOff(reasons: [OSType]?) -> Bool {
        powerOff.isPowerOff(reasons: reasons)
    }

    func quitAnswered(_ quit: Bool) {
        powerOff.answered(quit: quit)
    }

    func lockForPowerOff() async -> VaultLockOutcome {
        await engine.lockForPowerOff()
    }

    // A session left unlocked by an earlier run, thrown away unsaved.
    func discardRecovered() async -> Result<Void, VaultFailure> {
        await engine.discardRecovered()
    }

    // A session whose disk cannot be attached again, ended with its changes.
    func closeWithoutSaving() async -> Result<Void, VaultFailure> {
        await engine.closeWithoutSaving()
    }

    // The bare Mount folder, so the user can move out what keeps the disk from being mounted there.
    func showMountFolder() async {
        guard let url = await engine.openMountFolder() else { return }
        NSWorkspace.shared.open(url)
    }

    func dismissNotice() {
        lastNotice = nil
        lastNoticeAt = nil
    }

    func changePassword(current: String, new: String) async -> Result<Void, VaultFailure> {
        await engine.changePassword(current: current, new: new)
    }

    func forget() async -> Result<Void, VaultFailure> {
        await engine.forget()
    }

    // At the start and whenever the app becomes active, while a vault is set up: a file gone behind
    // the app's back raises one alert per detection, never on top of a flow's own — the offer of a
    // session from the last run, an unlock's — but once that is answered.
    func checkFile() {
        Task {
            await whenIdle()
            guard let found = await engine.checkFile() else { return }
            if flows > 0 {
                await whenIdle()
                guard status.fileMissing else { return }
            }
            await VaultFileFlow.fileGone(found.alert, path: found.path, vault: self)
        }
    }

    func showInFinder() {
        guard status.inFinder else { return }
        Task {
            if let target = await engine.finderTarget() { reveal(target) }
        }
    }

    // Never a window on the volume's root, which Finder opens bare (VaultFinderTarget).
    private func reveal(_ target: VaultFinderTarget) {
        switch target {
        case .link(let link): NSWorkspace.shared.activateFileViewerSelecting([link])
        case .folder(let folder): NSWorkspace.shared.open(folder)
        }
    }

    func setOpenInFinder(_ on: Bool) {
        openInFinder = on
        VaultSettings.openInFinder = on
    }

    func setForceAutoLock(_ on: Bool) {
        forceAutoLock = on
        VaultSettings.forceAutoLock = on
    }

    // The prompt stays while the password is tried; a wrong one brings the next ask, the end of the
    // asking a settle.
    func submitPassword(_ password: String) {
        guard let reply = passwordReply else { return }
        passwordReply = nil
        passwordPrompt?.checking = true
        reply.resume(returning: password)
    }

    func cancelPasswordPrompt() {
        let reply = passwordReply
        passwordReply = nil
        passwordPrompt = nil
        reply?.resume(returning: nil)
        onChange?()
    }

    // A password asked for an earlier step would hold a lock behind it; the one a lock asks for to
    // save a session taken over from an earlier run is that lock's own.
    func cancelPasswordPromptBeforeLock() {
        guard passwordPrompt?.reason != .saveRecovered else { return }
        cancelPasswordPrompt()
    }

    func message(for failure: VaultFailure) -> String {
        VaultEngine.message(failure)
    }

    private func ask(_ ask: PasswordAsk) {
        passwordReply?.resume(returning: nil)
        passwordReply = ask.reply
        passwordPrompt = ask.prompt
        onChange?()
    }

    private func requestPassword(_ prompt: VaultPasswordPrompt) async -> String? {
        await withCheckedContinuation { ask(PasswordAsk(prompt: prompt, reply: $0)) }
    }

    // A settle closes only a prompt whose password is being tried: one asked meanwhile stays.
    private func passwordSettled() {
        guard passwordPrompt?.checking == true else { return }
        passwordPrompt = nil
        onChange?()
    }

    // From the unlock on, so that what happens while it runs locks the vault right after it.
    private func show(_ new: VaultStatus) {
        let recovered = new.recovered && !status.recovered
        if new != status { status = new }
        if !statusKnown { statusKnown = true }
        let watch = new.hasSession || new.phase == .unlocking
        if watch != watching {
            watching = watch
            if watch { self.watch() } else { unwatch() }
        }
        if new.isConfigured != (activationObserver != nil) { watchActivation(new.isConfigured) }
        onChange?()
        if recovered { Task { await VaultFileFlow.offerRecovered(self) } }
    }

    // Screen lock, sleep and a switch to another user lock the vault, anyway when the setting says
    // so; a logout, restart or shutdown locks it anyway, as nothing can be asked then. An unmount or
    // eject of the vault's volume the app did not make locks it too.
    private func watch() {
        powerOff = VaultPowerOff()
        // The logout's quit has to reach applicationShouldTerminate, which locks the vault.
        ProcessInfo.processInfo.disableSuddenTermination()
        screenListener = screen.listen { [weak self] event in
            switch event {
            case .locked: self?.autoLock(.screenLocked)
            case .systemWillSleep: self?.autoLock(.systemSleep)
            case .unlocked: break
            }
        }
        let engine = engine
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { _ in
                engine.volumeUnmounted()
            },
            center.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.autoLock(.userSwitched) }
            },
            center.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.willPowerOff() }
            },
        ]
        log.debug("vault: watching the screen, sleep, user switches, logout and unmounts")
    }

    private func watchActivation(_ on: Bool) {
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        guard on else { return }
        activationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkFile() }
        }
        checkFile()
    }

    private func willPowerOff() {
        powerOff.announce()
        cancelPasswordPromptBeforeLock()
        Task { _ = await engine.lockAnyway(.powerOff) }
    }

    private func unwatch() {
        if let screenListener { screen.stopListening(screenListener) }
        screenListener = nil
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        workspaceObservers = []
        ProcessInfo.processInfo.enableSuddenTermination()
        log.debug("vault: no longer watching the screen, sleep, user switches, logout and unmounts")
    }

    private func autoLock(_ trigger: VaultLockTrigger) {
        Task { _ = await lockAutomatically(trigger) }
    }

    private func lockAutomatically(_ trigger: VaultLockTrigger) async -> VaultLockOutcome {
        forceAutoLock ? await engine.lockAnyway(trigger) : await engine.lock(trigger)
    }
}
