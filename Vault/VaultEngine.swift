import Foundation
import os

nonisolated enum VaultPhase: Equatable, Sendable {
    case notConfigured
    case locked
    case unlocking
    case unlocked
    case locking
    // Create, adopt, relocate, change password or forget.
    case working
}

nonisolated struct VaultStatus: Equatable, Sendable {
    var phase = VaultPhase.notConfigured
    var filePath: String?
    var vaultID: String?
    // The vault is unlocked: a session exists, whether its volume is mounted right now or not.
    var hasSession = false
    // Only while the session's volume is mounted at its mount point.
    var mountPath: String?
    // Only while it is mounted there writable and shown by Finder, as a session taken over from an
    // earlier run or a read-only one is not: Show in Finder has nothing to show otherwise.
    var inFinder = false
    // The session came back from an earlier run of the app: its key is read when it is locked, and
    // it can be saved or discarded.
    var recovered = false
    // A recovered session that its run had saved, whose disk could not be removed.
    var recoveredSaved = false
    // The session's image could not be attached again: a lock retries, or the user closes it without
    // saving.
    var diskUnavailable = false
    // What kept it from being attached was something in the Mount folder; Show Folder opens it.
    var mountFolderNotEmpty = false
    // From the header the last unlock or write saw; unknown until then.
    var writtenAt: Date?
    var fileMissing = false
    // Set with fileMissing when the file was found in the session folder, where it never lives.
    var misplaced = false
    // Set with fileMissing when the place the file was kept in is away, not the file.
    var placeAway: VaultFilePlace?

    var isConfigured: Bool { phase != .notConfigured }
    var fileName: String? { filePath.map { URL(filePath: $0).lastPathComponent } }
}

nonisolated struct VaultPasswordPrompt: Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        // Debug builds: every unlock.
        case unlock
        case keyMissing
        // The password was changed on another device: the stored key's key_id is not the file's.
        case keyOutdated
        case keychainFailed
        case relocate
        // A session left from an earlier run is being saved, and its key is not in memory.
        case saveRecovered
        // A vault not set up on this Mac yet is being opened.
        case adopt
    }

    var reason: Reason
    var fileName: String
    var retry: Bool
    // The password was given and is being tried.
    var checking = false
}

nonisolated enum VaultFailure: Error, Equatable, Sendable {
    case cancelled
    case notConfigured
    case stillUnlocked
    case passwordsDiffer
    case weakPassword
    case invalidName
    case alreadyExists
    // The folder takes no new files, as the root of a Google Drive account.
    case folderNotWritable(googleDrive: Bool)
    case notFound
    case notAVault
    case unsupportedVersion
    case damaged
    case wrongPassword
    case differentVault
    case changedOnDisk
    // The unlocked vault holds changes not saved yet.
    case unsavedChanges
    case onVaultDisk
    case fileMisplaced
    case spotlightIndexing
    case read(String)
    case write(String)
    case mount(String)
    // This Mac lacks the free space for the vault's disk.
    case noRoom
    // Only a session left by an earlier run can be discarded.
    case notRecovered
    // Something lies in the bare mount point, which a mount would hide.
    case mountFolderNotEmpty
    // Close Without Saving found the disk back, so it threw nothing away.
    case diskAvailable
}

nonisolated enum VaultUnlockOutcome: Equatable, Sendable {
    // Where Finder shows it; nil while the volume is not mounted.
    case unlocked(VaultFinderTarget?)
    case alreadyUnlocked(VaultFinderTarget?)
}

nonisolated enum VaultLockOutcome: Equatable, Sendable {
    case locked
    case notUnlocked
    // The unmount was refused without force: nothing was written, and lockAnyway can go ahead.
    // `process` is a program found holding a file on the disk. Only an automatic lock posts a notice
    // for it.
    case busy(process: String?)
    // Something kept the content from being saved anywhere; a notice said what. Nothing is lost.
    case keptUnlocked
    // Saved, but the disk could not be removed: the vault stays unlocked on content already written.
    case savedDiskLeft
    // The image could not be attached again, with what the attach answered: nothing was written, and
    // only closeWithoutSaving ends the session if it never comes back.
    case diskUnavailable(String)
    // At a logout, restart or shutdown with the disk unavailable: the key is gone, and the next start
    // deletes the image and says what was lost.
    case closedWithoutSaving
}

// The controller's copy of a notice arrives on a stream of its own, possibly after the lock that
// posted it has returned, so a quit's alert takes the lock's own.
nonisolated struct VaultQuitLock: Sendable {
    var outcome: VaultLockOutcome
    var notice: VaultNotice?
}

nonisolated enum VaultLockTrigger: String, Sendable {
    case user
    case screenLocked
    case systemSleep
    case userSwitched
    case quit
    case powerOff
    // Someone else unmounted or ejected the volume, as Finder's Eject does.
    case ejected

    // A lock the user asked for answers a busy volume with an alert that offers Lock Anyway; any
    // other lock leaves the vault unlocked and says so in a notice.
    var asksWhenBusy: Bool { self == .user || self == .quit }
}

// Every operation runs to its end before the next starts, in the order asked, password prompts
// included. The keys and the session live only here.
actor VaultEngine {
    private struct Session {
        var volume: VaultSessionVolume
        // nil for a session taken over from an earlier run: its image cannot be attached again.
        var passphrase: SessionKey?
        var header: VaultHeader?
        var key: VaultKey?
        // The vault file as the unlock found it, or as the last write left it.
        var mark: VaultFileMark?
        // What the content was at the unlock or the last save; unknown for a session from an earlier
        // run, which then counts as changed.
        var snapshot: VaultSnapshot?
        var vaultID: Data
        // A lock saved it but could not eject it: read-only since, so the next lock only ejects.
        var saved = false
        // Why the image could not be attached again; nil while it is attached.
        var unavailable: SessionDiskError?
        // The last operation on the disk left the volume mounted at the mount point, so its unmount
        // since is someone else's; one the app's own failure left unmounted is not.
        var leftMounted = true
        // A lock found the volume mounted elsewhere and could not unmount it there: its unmount since
        // is someone else's too.
        var mountedElsewhere = false

        var record: VaultSessionRecord { VaultSessionRecord(vaultID: vaultID, volume: volume, mark: mark, finished: true, saved: saved) }
    }

    private typealias Job = @Sendable (isolated VaultEngine) async -> Void

    private let keys: VaultKeyStore?
    private let askPassword: @Sendable (VaultPasswordPrompt) async -> String?
    private let passwordSettled: @Sendable () -> Void
    private let post: @Sendable (VaultNotice) -> Void
    private let publish: @Sendable (VaultStatus) -> Void
    private let commands: AsyncStream<Job>.Continuation
    private let writer = VaultWriter()
    private let log = Logger(subsystem: "app.cue.vault", category: "vault")
    private var settings: VaultSettings?
    private var session: Session?
    private var status = VaultStatus()
    private var fileAlerts = VaultFileAlerts()
    private var lastPosted: VaultNotice?

    init(
        keys: VaultKeyStore?, askPassword: @escaping @Sendable (VaultPasswordPrompt) async -> String?,
        passwordSettled: @escaping @Sendable () -> Void, notice: @escaping @Sendable (VaultNotice) -> Void,
        publish: @escaping @Sendable (VaultStatus) -> Void
    ) {
        self.keys = keys
        self.askPassword = askPassword
        self.passwordSettled = passwordSettled
        self.post = notice
        self.publish = publish
        let (stream, continuation) = AsyncStream.makeStream(of: Job.self)
        commands = continuation
        Task {
            for await job in stream {
                await job(self)
            }
        }
        continuation.yield { await $0.start() }
    }

    private func notice(_ notice: VaultNotice) {
        lastPosted = notice
        post(notice)
    }

    private nonisolated func perform<T: Sendable>(_ body: @escaping @Sendable (isolated VaultEngine) async -> T) async -> T {
        await withCheckedContinuation { continuation in
            commands.yield { engine in continuation.resume(returning: await body(engine)) }
        }
    }

    nonisolated func create(in folder: URL, name: String, password: String) async -> Result<Void, VaultFailure> {
        await perform { $0.doCreate(in: folder, name: name, password: password) }
    }

    nonisolated func adopt(_ file: URL, password: String) async -> Result<Void, VaultFailure> {
        await perform { $0.doAdopt(file, password: password) }
    }

    nonisolated func relocate(to file: URL, checkingKey: Bool) async -> Result<Void, VaultFailure> {
        await perform { await $0.doRelocate(to: file, checkingKey: checkingKey) }
    }

    nonisolated func unlock() async -> Result<VaultUnlockOutcome, VaultFailure> {
        await perform { await $0.doUnlock() }
    }

    // Without force, a busy volume keeps the vault unlocked with nothing written (`busy`).
    nonisolated func lock(_ trigger: VaultLockTrigger) async -> VaultLockOutcome {
        await perform { await $0.doLock(trigger, force: false) }
    }

    // Takes the volume from the apps that hold files on it; everything else as a lock.
    nonisolated func lockAnyway(_ trigger: VaultLockTrigger) async -> VaultLockOutcome {
        await perform { await $0.doLock(trigger, force: true) }
    }

    nonisolated func lockForQuit(force: Bool) async -> VaultQuitLock {
        await perform { engine in
            engine.lastPosted = nil
            let outcome = await engine.doLock(.quit, force: force)
            return VaultQuitLock(outcome: outcome, notice: engine.lastPosted)
        }
    }

    // A logout, restart or shutdown: locked anyway, and closed without saving when its image cannot
    // be attached, as nothing can wait.
    nonisolated func lockForPowerOff() async -> VaultLockOutcome {
        await perform { await $0.doLockForPowerOff() }
    }

    // A session taken over from an earlier run, thrown away with whatever it holds.
    nonisolated func discardRecovered() async -> Result<Void, VaultFailure> {
        await perform { await $0.doDiscardRecovered() }
    }

    // A session whose image cannot be attached again, ended with its changes after the user agreed.
    nonisolated func closeWithoutSaving() async -> Result<Void, VaultFailure> {
        await perform { await $0.doCloseWithoutSaving() }
    }

    // nil while something is mounted on it.
    nonisolated func openMountFolder() async -> URL? {
        await perform { _ in SessionDisk.openMountFolder() }
    }

    // nil while the volume is not mounted at its mount point.
    nonisolated func finderTarget() async -> VaultFinderTarget? {
        await perform { engine in engine.session.flatMap { SessionDisk.finderTarget($0.volume) } }
    }

    nonisolated func changePassword(current: String, new: String) async -> Result<Void, VaultFailure> {
        await perform { await $0.doChangePassword(current: current, new: new) }
    }

    nonisolated func forget() async -> Result<Void, VaultFailure> {
        await perform { $0.doForget() }
    }

    // Read only once the stored settings were, so a file opened at launch is not taken for a first one.
    nonisolated func configured() async -> VaultSettings? {
        await perform { $0.settings }
    }

    nonisolated func volumeUnmounted() {
        commands.yield { await $0.checkVolume() }
    }

    // nil while no vault is set up or nothing is to be said; else the alert and the file's last path.
    // The lookup runs off the engine's queue on a copy of the settings, so a File Provider slow to
    // answer holds up no lock; what it found is handed back to the engine.
    nonisolated func checkFile() async -> (alert: VaultFileAlert, path: String)? {
        guard let settings = await configured() else { return nil }
        let found = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: VaultFiles.check(settings)) }
        }
        return await perform { $0.noteFileCheck(found, of: settings) }
    }

    // MARK: State

    // Nothing but the stored settings is read until a vault is configured; a session an earlier run
    // left is looked for only when one is.
    private func start() async {
        settings = VaultSettings.load()
        guard settings != nil else {
            show()
            return
        }
        status.phase = .locked
        SessionDisk.allowLink(false)
        await VaultToolStep.$current.withValue(.checking) { await takeOverLeftSession() }
        noteMount()
        // Also what a crash between opening it and mounting on it left open.
        closeBareMountPoint(session)
        settle()
    }

    // An attached image with a finished unlock, or one without a readable record, is taken over as
    // unlocked, to be saved or discarded; one saved before its disk was left is removed while its
    // volume is still read-only, as is one whose unlock never finished, and one whose key went with a
    // restart is deleted, and its loss said.
    private func takeOverLeftSession() async {
        switch SessionDisk.left() {
        case .none:
            break
        case .stale:
            SessionDisk.deleteFiles()
        case .lost:
            log.error("the last session's image outlived its key; deleted")
            SessionDisk.deleteFiles()
            notice(.lastSessionLost)
        case .unfinished(let record):
            log.info("a session image whose unlock never finished is removed")
            if !(await SessionDisk.remove(record.volume)) { notice(.unlockDiskLeft) }
        case .saved(var record):
            var volume = record.volume
            if case .mounted(_, true) = await SessionDisk.state(&volume) {
                log.error("a session saved before was made writable since; taken over")
                record.saved = false
                SessionDisk.save(record)
                await takeOver(record)
            } else {
                log.info("a session saved before its disk was left is removed")
                if !(await SessionDisk.remove(record.volume)) { await takeOver(record) }
            }
        case .attached(let record):
            await takeOver(record)
        case .orphan:
            guard let settings, let volume = await SessionDisk.discover() else {
                log.error("session image without a record left alone")
                notice(.leftAlone)
                return
            }
            log.error("session image without a record; taken over without the vault file's mark")
            await takeOver(VaultSessionRecord(vaultID: settings.vaultID, volume: volume, mark: nil, finished: true))
        case .foreign(let reason):
            log.error("session image left alone: \(reason, privacy: .public)")
            notice(.leftAlone)
        }
    }

    // Mounted back at the mount point, writable unless its run saved it, so Not Now leaves a vault to
    // work in, also after a crash in the middle of a lock.
    private func takeOver(_ record: VaultSessionRecord) async {
        var current = Session(
            volume: record.volume, passphrase: nil, header: nil, key: nil, mark: record.mark, snapshot: nil, vaultID: record.vaultID,
            saved: record.saved
        )
        let presence = await bringBack(&current, force: false)
        switch presence {
        case .mounted, .unmounted:
            if !(await remount(&current)) { log.error("session from an earlier run not mounted as it was") }
        case .lost, .savedAndGone:
            log.error("session from an earlier run detached meanwhile; deleted")
            SessionDisk.deleteFiles()
            if presence == .lost { notice(.lastSessionLost) }
            return
        default:
            log.error("session from an earlier run not checked: \(presence.description, privacy: .public)")
        }
        session = current
        SessionDisk.save(current.record)
        status.recovered = true
        log.info("session from an earlier run taken over")
    }

    private func show() {
        status.filePath = settings?.path
        status.vaultID = settings?.vaultID.hex
        status.hasSession = session != nil
        status.mountPath = session.flatMap { SessionDisk.isMounted($0.volume) ? SessionDisk.mountPath : nil }
        status.inFinder = !status.recovered && session.map { SessionDisk.isShown($0.volume) } == true
        status.recoveredSaved = status.recovered && session?.saved == true
        status.diskUnavailable = session?.unavailable != nil
        if case .notEmpty? = session?.unavailable { status.mountFolderNotEmpty = true } else { status.mountFolderNotEmpty = false }
        if settings == nil { status.phase = .notConfigured }
        publish(status)
    }

    // At the end of every operation on the disk.
    private func noteMount() {
        guard var current = session else { return }
        current.leftMounted = SessionDisk.isMounted(current.volume)
        session = current
    }

    private func setPhase(_ phase: VaultPhase) {
        status.phase = phase
        show()
    }

    private func settle() {
        setPhase(settings == nil ? .notConfigured : session != nil ? .unlocked : .locked)
    }

    private func adoptSettings(url: URL, bookmark: Data, vaultID: Data) {
        if let old = settings, old.vaultID != vaultID { keys?.delete(vaultID: old.vaultID) }
        let new = VaultSettings(bookmark: bookmark, path: url.path(percentEncoded: false), vaultID: vaultID)
        new.save()
        settings = new
        status.fileMissing = false
        status.misplaced = false
        status.placeAway = nil
    }

    // MARK: Setup

    private func doCreate(in folder: URL, name: String, password: String) -> Result<Void, VaultFailure> {
        guard session == nil else { return .failure(.stillUnlocked) }
        guard VaultPassword.isAcceptableNew(password) else { return .failure(.weakPassword) }
        guard !VaultFiles.isForbidden(folder) else { return .failure(.onVaultDisk) }
        if let refusal = VaultFiles.refusal(of: folder) { return .failure(refusal) }
        setPhase(.working)
        defer { settle() }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("."), !trimmed.contains("/"), !trimmed.contains(":") else {
            return .failure(.invalidName)
        }
        let fileName = trimmed.lowercased().hasSuffix(".cuevault") ? trimmed : "\(trimmed).cuevault"
        let url = folder.appending(path: fileName, directoryHint: .notDirectory)
        guard !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            return .failure(.alreadyExists)
        }
        let staged: VaultStaged
        let sealed: SealedVault
        do {
            staged = try VaultFiles.stage(for: url)
            sealed = try writer.create(password: password, to: staged)
            try staged.finish()
            try VaultFiles.create(url, with: staged, writing: .newVault)
            adoptSettings(url: url, bookmark: try VaultFiles.bookmark(for: url), vaultID: sealed.header.vaultID)
        } catch {
            return .failure(Self.failure(error))
        }
        status.writtenAt = Date(timeIntervalSince1970: TimeInterval(sealed.header.writtenAt))
        keys?.store(sealed.key, vaultID: sealed.header.vaultID)
        log.info("vault created")
        return .success(())
    }

    private func doAdopt(_ url: URL, password: String) -> Result<Void, VaultFailure> {
        guard session == nil else { return .failure(.stillUnlocked) }
        guard !VaultFiles.isForbidden(url) else { return .failure(.onVaultDisk) }
        setPhase(.working)
        defer { settle() }
        do {
            let file = try VaultFiles.open(url)
            let opened = try VaultContainer.open(file, password: password)
            adoptSettings(url: url, bookmark: try VaultFiles.bookmark(for: url), vaultID: opened.header.vaultID)
            status.writtenAt = Date(timeIntervalSince1970: TimeInterval(opened.header.writtenAt))
            keys?.store(opened.key, vaultID: opened.header.vaultID)
            log.info("vault adopted")
            return .success(())
        } catch {
            return .failure(Self.failure(error))
        }
    }

    // While unlocked only a file that went missing may be located: the lock compares the file with
    // the one the vault was unlocked from. Without checkingKey an unlock follows and asks for the key
    // itself, so the user is asked once.
    private func doRelocate(to url: URL, checkingKey: Bool) async -> Result<Void, VaultFailure> {
        guard let settings else { return .failure(.notConfigured) }
        guard session == nil || status.fileMissing else { return .failure(.stillUnlocked) }
        guard !VaultFiles.isForbidden(url) else { return .failure(.onVaultDisk) }
        setPhase(.working)
        defer { settle() }
        do {
            let file = try VaultFiles.open(url)
            let header = try VaultHeader.parse(file).header
            guard header.vaultID == settings.vaultID else { return .failure(.differentVault) }
            if checkingKey, case .failure(let failure) = await key(for: file, header: header, fileName: url.lastPathComponent, prompt: .relocate) {
                return .failure(failure)
            }
            adoptSettings(url: url, bookmark: try VaultFiles.bookmark(for: url), vaultID: settings.vaultID)
            status.writtenAt = Date(timeIntervalSince1970: TimeInterval(header.writtenAt))
            log.info("vault location changed")
            return .success(())
        } catch {
            return .failure(Self.failure(error))
        }
    }

    // Never the file, only what points at it and its key.
    private func doForget() -> Result<Void, VaultFailure> {
        guard let settings else { return .failure(.notConfigured) }
        guard session == nil else { return .failure(.stillUnlocked) }
        keys?.delete(vaultID: settings.vaultID)
        VaultSettings.forget()
        // A start without a vault reads nothing, so a home folder link a crash left goes now, not then.
        SessionDisk.closeMountPoint()
        self.settings = nil
        status = VaultStatus()
        fileAlerts = VaultFileAlerts()
        show()
        log.info("vault forgotten")
        return .success(())
    }

    // Where the bookmark and the path led, never the file's content; dropped when the settings
    // changed meanwhile.
    private func noteFileCheck(_ found: VaultFileLookup, of checked: VaultSettings) -> (alert: VaultFileAlert, path: String)? {
        guard let settings, settings.vaultID == checked.vaultID, settings.path == checked.path, settings.bookmark == checked.bookmark
        else { return nil }
        _ = note(found, of: settings)
        show()
        guard let alert = fileAlerts.next(fileCheck, unlocked: session != nil), let path = self.settings?.path else { return nil }
        return (alert, path)
    }

    private var fileCheck: VaultFileCheck {
        guard status.fileMissing else { return .present }
        if status.misplaced { return .misplaced }
        return status.placeAway.map(VaultFileCheck.placeAway) ?? .missing
    }

    // MARK: Keys

    // The stored key when it opens this file's first segment; otherwise the master password, whose
    // key is stored again. A wrong password asks again until the user gives up.
    private func key(
        for file: VaultDescriptor, header: VaultHeader, fileName: String, prompt: VaultPasswordPrompt.Reason
    ) async -> Result<VaultKey, VaultFailure> {
        var reason = prompt
        if let keys {
            switch await Self.readKey(keys, vaultID: header.vaultID) {
            case .found(let key) where key.keyID == header.keyID:
                if VaultContainer.opens(file, header: header, key: key) { return .success(key) }
                log.error("vault: the stored key did not open the file, asking for the password")
                reason = .keychainFailed
            case .found:
                reason = .keyOutdated
            case .missing:
                reason = .keyMissing
            case .cancelled:
                return .failure(.cancelled)
            case .failed:
                reason = .keychainFailed
            }
        }
        // Ends the asking once the password opened the file or the asking stopped.
        defer { passwordSettled() }
        var retry = false
        while true {
            guard let password = await askPassword(VaultPasswordPrompt(reason: reason, fileName: fileName, retry: retry))
            else { return .failure(.cancelled) }
            do {
                let key = try VaultContainer.unwrap(header, password: password)
                keys?.store(key, vaultID: header.vaultID)
                return .success(key)
            } catch {
                retry = true
            }
        }
    }

    // The keychain shows Touch ID or the password sheet and blocks until the user answers.
    private static func readKey(_ keys: VaultKeyStore, vaultID: Data) async -> VaultKeyRead {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: keys.read(vaultID: vaultID, reason: String(localized: "unlock your vault")))
            }
        }
    }

    // MARK: Unlock

    private func doUnlock() async -> Result<VaultUnlockOutcome, VaultFailure> {
        let result = await VaultToolStep.$current.withValue(.unlocking) { await unlockNow() }
        noteMount()
        return result
    }

    // The key first, then the free space, then the session's image made and attached, and the vault
    // streamed onto it in one pass; any failure after the image exists removes it again.
    private func unlockNow() async -> Result<VaultUnlockOutcome, VaultFailure> {
        guard let settings else { return .failure(.notConfigured) }
        if session != nil {
            await recheck()
            if let session { return .success(.alreadyUnlocked(SessionDisk.finderTarget(session.volume))) }
        }
        setPhase(.unlocking)
        defer { settle() }
        guard let url = resolve(settings) else {
            fileAlerts.shown(fileCheck)
            return .failure(notFound)
        }
        let file: VaultDescriptor
        let header: VaultHeader
        let mark: VaultFileMark
        do {
            file = try VaultFiles.open(url)
            header = try VaultHeader.parse(file).header
            mark = try VaultFileMark(file)
        } catch {
            return .failure(Self.failure(error))
        }
        guard header.vaultID == settings.vaultID else { return .failure(.differentVault) }
        let vaultKey: VaultKey
        switch await key(for: file, header: header, fileName: url.lastPathComponent, prompt: .unlock) {
        case .success(let value): vaultKey = value
        case .failure(let failure): return .failure(failure)
        }
        guard let archiveSize = VaultContainer.archiveSize(fileSize: file.size) else { return .failure(.damaged) }
        guard let free = SessionDisk.hostFree(),
              let gibibytes = VaultSessionSizing.imageSize(containerSize: file.size, archiveSize: archiveSize, hostFree: free)
        else { return .failure(.noRoom) }
        if let blocked = await clearLeftFiles() { return .failure(blocked) }
        SessionDisk.allowLink(true)
        let passphrase = SessionKey()
        var failure: VaultFailure?
        do {
            let (volume, snapshot) = try await VaultSessionFill.run(
                create: { () async throws -> VaultSessionVolume in
                    do {
                        let name = VaultDiskName.current
                        try await SessionDisk.create(gibibytes: gibibytes, volumeName: name, key: passphrase)
                        let volume = try await SessionDisk.attach(key: passphrase, .new(volumeName: name))
                        guard SessionDisk.save(VaultSessionRecord(vaultID: settings.vaultID, volume: volume, mark: nil, finished: false))
                        else { throw Self.recordFailure }
                        return volume
                    } catch {
                        await self.discard(nil)
                        throw error
                    }
                },
                fill: { volume in
                    let snapshot = try await self.fill(volume, from: file, header: header, key: vaultKey)
                    // A start after a crash knows the session by this record alone.
                    guard SessionDisk.save(VaultSessionRecord(vaultID: settings.vaultID, volume: volume, mark: mark, finished: true))
                    else { throw Self.recordFailure }
                    return snapshot
                },
                discard: { volume in await self.discard(volume) }
            )
            session = Session(
                volume: volume, passphrase: passphrase, header: header, key: vaultKey, mark: mark, snapshot: snapshot,
                vaultID: settings.vaultID
            )
        } catch let error as VaultFailure {
            failure = error
        } catch let error as SessionDiskError {
            log.error("session disk not set up: \(error.message, privacy: .public)")
            switch error {
            case .notEmpty: failure = .mountFolderNotEmpty
            case .failed(let detail): failure = .mount(detail)
            default: failure = .mount(error.message)
            }
        } catch {
            log.error("vault extraction failed: \(Self.describe(error), privacy: .public)")
            failure = Self.isOutOfSpace(error) ? .noRoom : .mount(String(localized: "The vault's files could not be put on its disk. \(Self.describe(error))"))
        }
        if let failure { return .failure(failure) }
        status.writtenAt = Date(timeIntervalSince1970: TimeInterval(header.writtenAt))
        status.recovered = false
        log.info("vault unlocked")
        return .success(.unlocked(session.flatMap { SessionDisk.finderTarget($0.volume) }))
    }

    // Everything goes through a descriptor of the mount point taken while the session's volume is
    // mounted there, so nothing lands in the folder beneath; it is closed before any unmount.
    private func fill(_ volume: VaultSessionVolume, from file: VaultDescriptor, header: VaultHeader, key: VaultKey) async throws -> VaultSnapshot {
        let root = try SessionDisk.openMount(volume)
        switch try await SessionDisk.keepSpotlightOut(volume, root: root) {
        case .off:
            break
        case .indexing:
            notice(.spotlightIndexing)
            throw VaultFailure.spotlightIndexing
        case .unchecked(let reason):
            throw VaultFailure.mount(String(localized: "Spotlight's state on it was not checked. \(reason)"))
        }
        return try VaultSessionFill.fill(file, header: header, key: key, into: root)
    }

    // An unlock's image that holds nothing worth keeping.
    private func discard(_ volume: VaultSessionVolume?) async {
        guard await SessionDisk.remove(volume) else {
            log.error("session image of a failed unlock left attached")
            notice(.unlockDiskLeft)
            return
        }
    }

    // What an earlier session left and the start could not remove: a new image goes only where
    // nothing is.
    private func clearLeftFiles() async -> VaultFailure? {
        switch SessionDisk.left() {
        case .none:
            return nil
        case .stale, .lost:
            return SessionDisk.deleteFiles() ? nil : .mount(String(localized: "The last session's disk image could not be deleted."))
        case .unfinished(let record), .saved(let record):
            return await SessionDisk.remove(record.volume) ? nil : .mount(String(localized: "The disk of an earlier session is still attached."))
        case .attached:
            return .mount(String(localized: "A session of the vault from an earlier run is still attached. Restart Cue Vault to save or discard it."))
        case .orphan:
            return .mount("\(VaultNotice.leftAlone.text.subtitle) \(VaultNotice.leftAloneBody)")
        case .foreign(let reason):
            return .mount("\(reason). \(VaultNotice.leftAloneBody)")
        }
    }

    private static let recordFailure = VaultFailure.mount(String(localized: "Its session record could not be written, so the disk was removed again."))

    private func resolve(_ settings: VaultSettings) -> URL? {
        note(VaultFiles.check(settings), of: settings)
    }

    private func note(_ found: VaultFileLookup, of settings: VaultSettings) -> URL? {
        let url: URL
        let bookmark: Data?
        switch found.resolution {
        case .found(let found, let refreshed):
            url = found
            bookmark = refreshed
        case .missing:
            status.fileMissing = true
            status.misplaced = false
            status.placeAway = found.placeAway
            log.error("vault file not found\(self.status.placeAway == nil ? "" : ", its place is away", privacy: .public)")
            return nil
        case .misplaced:
            log.error("vault file found in the session folder")
            status.fileMissing = true
            status.misplaced = true
            status.placeAway = nil
            return nil
        }
        status.fileMissing = false
        status.misplaced = false
        status.placeAway = nil
        if bookmark != nil || url.path(percentEncoded: false) != settings.path {
            var updated = settings
            updated.bookmark = bookmark ?? settings.bookmark
            updated.path = url.path(percentEncoded: false)
            updated.save()
            self.settings = updated
        }
        return url
    }

    // Once resolve found nothing.
    private var notFound: VaultFailure {
        status.misplaced ? .fileMisplaced : .notFound
    }

    // MARK: Lock

    // Whatever the outcome, a mount point left with nothing mounted on it is closed, and the home
    // folder's link goes: an unmount the app did not make leaves it open, whether the lock then failed
    // before it mounted anything, was refused or was cancelled.
    private func doLock(_ trigger: VaultLockTrigger, force: Bool) async -> VaultLockOutcome {
        let outcome = await VaultToolStep.$current.withValue(.locking) { await lockNow(trigger, force: force) }
        noteMount()
        closeBareMountPoint(session)
        return outcome
    }

    // The key first, then the volume unmounted and mounted again read-only — unless it is read-only at
    // the mount point already, as an image attached again is — so nothing changes between reading the
    // content and ejecting the disk. Unchanged content is not written; changed content is sealed in
    // one pass into a staged file that replaces the vault file only while it is the one unlocked.
    // Whatever fails before the content is saved somewhere leaves the volume writable again and the
    // vault unlocked; once saved, it stays read-only until the eject. An eject that cuts a step short
    // starts the lock over, at most twice: its detach may come only after the first new start found the
    // image still attached.
    private func lockNow(_ trigger: VaultLockTrigger, force: Bool, restarts: Int = 0) async -> VaultLockOutcome {
        let mayRestart = restarts < 2
        guard var current = session else { return .notUnlocked }
        log.info("vault lock (\(trigger.rawValue, privacy: .public)\(force ? ", anyway" : "", privacy: .public))")
        setPhase(.locking)
        defer { settle() }
        let presence = await bringBack(&current, force: force)
        session = current
        switch presence {
        case .lost:
            sessionLost()
            return .locked
        case .savedAndGone:
            endSaved()
            return .locked
        case .unavailable(let reason):
            log.error("session image not available: \(reason, privacy: .public)")
            // A logout posts nothing: it cannot wait for the disk, and closes the session instead.
            if trigger != .powerOff { notice(.diskUnavailable(detail: reason)) }
            return .diskUnavailable(reason)
        case .busy(let process):
            if !trigger.asksWhenBusy { notice(.busy(process: process)) }
            return .busy(process: process)
        case .stopped:
            notice(.stopped(saved: current.saved))
            return current.saved ? .savedDiskLeft : .keptUnlocked
        case .unknown(let reason):
            if mayRestart, await ejectedMeanwhile(trigger == .ejected || restarts > 0, &current) { return await lockNow(trigger, force: force, restarts: restarts + 1) }
            log.error("session volume not checked: \(reason, privacy: .public)")
            notice(.unverified(saved: current.saved))
            return current.saved ? .savedDiskLeft : .keptUnlocked
        case .mounted, .unmounted:
            break
        }
        // As bringBack found it; read again only after a password prompt, which may take a while.
        var readOnly = presence == .mounted(writable: false)
        if current.saved, readOnly {
            log.info("vault saved before, its disk read-only since; ejecting it")
            return await eject(&current)
        }
        if current.saved {
            current.saved = false
            SessionDisk.save(current.record)
            session = current
        }
        if current.key == nil || current.header == nil {
            guard await recoverKey(&current) else { return .keptUnlocked }
            session = current
            readOnly = await readOnlyAtMountPoint(&current)
        }
        if !readOnly {
            if SessionDisk.isMounted(current.volume) {
                let unmounted = await SessionDisk.unmount(current.volume, force: force)
                switch unmounted {
                case .unmounted:
                    break
                case .busy(let process):
                    if !trigger.asksWhenBusy { notice(.busy(process: process)) }
                    return .busy(process: process)
                case .unverified(let reason), .failed(let reason):
                    switch await unmountRace(trigger == .ejected || restarts > 0, mayRestart: mayRestart, &current) {
                    case .goOn:
                        log.info("the session volume was unmounted by someone else meanwhile; going on")
                    case .startOver:
                        return await lockNow(trigger, force: force, restarts: restarts + 1)
                    case .fail:
                        log.error("session volume not unmounted: \(reason, privacy: .public)")
                        if case .failed = unmounted {
                            notice(.notSaved(reason: String(localized: "The vault's disk could not be made read-only for saving."), detail: reason))
                        } else {
                            notice(.unverified(saved: false))
                        }
                        return .keptUnlocked
                    }
                case .stopped:
                    notice(.stopped(saved: false))
                    return .keptUnlocked
                }
            }
            do {
                try await SessionDisk.mount(&current.volume, readOnly: true)
            } catch {
                if mayRestart, await ejectedMeanwhile(trigger == .ejected || restarts > 0, &current) { return await lockNow(trigger, force: force, restarts: restarts + 1) }
                log.error("session volume could not be mounted read-only: \(error.message, privacy: .public)")
                await reopen(&current)
                session = current
                if case .stopped = error {
                    notice(.stopped(saved: false))
                } else {
                    notice(.notSaved(reason: String(localized: "The vault's disk could not be made read-only for saving."), detail: error.message))
                }
                return .keptUnlocked
            }
        }
        if case .failed(let failure) = await save(&current) {
            // Gone from the mount point while it was read: unmounted or ejected by someone else. The
            // lock starts over once, so the failure it caused is not said.
            if mayRestart, !SessionDisk.isMounted(current.volume) {
                log.info("the session volume went during the save; starting over")
                session = current
                return await lockNow(trigger, force: force, restarts: restarts + 1)
            }
            if let failure { notice(failure) }
            await reopen(&current)
            session = current
            return .keptUnlocked
        }
        current.saved = true
        SessionDisk.save(current.record)
        session = current
        return await eject(&current)
    }

    // An eject unmounts the volume first and detaches the image after, so a lock may come in between
    // and find the image going — the lock the eject set off, or any lock an eject came in the middle
    // of. Gone, the lock starts over and attaches it again; half gone, a state not known, only once an
    // eject is known to be under way: it set the lock off, or cut it short before.
    private func ejectedMeanwhile(_ ejecting: Bool, _ current: inout Session) async -> Bool {
        switch await SessionDisk.state(&current.volume) {
        case .detached:
            break
        case .unknown where ejecting:
            break
        case .mounted, .unmounted, .unknown:
            return false
        }
        log.info("the session image went during the lock; starting over")
        session = current
        return true
    }

    // The volume gone from the mount point under the lock's own unmount: diskutil may say so only a
    // moment later.
    private func unmountRace(_ ejecting: Bool, mayRestart: Bool, _ current: inout Session) async -> VaultUnmountRace {
        if !SessionDisk.isMounted(current.volume) { await SessionDisk.awaitUnmounted(current.volume) }
        let decision = VaultUnmountRace.decide(await SessionDisk.state(&current.volume), ejecting: ejecting, mayRestart: mayRestart)
        if decision == .startOver {
            log.info("the session image went during the lock; starting over")
            session = current
        }
        return decision
    }

    private func readOnlyAtMountPoint(_ current: inout Session) async -> Bool {
        guard case .mounted(let path, false) = await SessionDisk.state(&current.volume) else { return false }
        return SessionDisk.samePath(path, SessionDisk.mountPath)
    }

    // Of a saved session, read-only by now, so an eject without force refused is followed by a forced
    // one. One that fails leaves the volume read-only and the record saying so: the next lock only
    // ejects, and a start after a crash removes it without asking.
    private func eject(_ current: inout Session) async -> VaultLockOutcome {
        var ejected = await SessionDisk.eject(current.volume, force: false)
        if case .busy = ejected { ejected = await SessionDisk.eject(current.volume, force: true) }
        // Someone else's eject that came meanwhile did it: the content is saved.
        if ejected != .ejected, SessionDisk.image() == .detached {
            log.info("the saved session's image was ejected meanwhile")
            ejected = .ejected
        }
        switch ejected {
        case .ejected:
            break
        case .busy(let reason):
            log.error("session image not ejected: \(reason, privacy: .public)")
            notice(.diskLeft)
            return .savedDiskLeft
        case .unverified(let reason):
            log.error("session image left alone: \(reason, privacy: .public)")
            notice(.unverified(saved: true))
            return .savedDiskLeft
        case .stopped:
            notice(.stopped(saved: true))
            return .savedDiskLeft
        }
        if !SessionDisk.deleteFiles() { log.error("session files not deleted after the eject") }
        end()
        await SessionDisk.clearQuickLookCache()
        log.info("vault locked")
        return .locked
    }

    private enum Presence: Equatable, CustomStringConvertible {
        // At the mount point.
        case mounted(writable: Bool)
        case unmounted
        // The image is gone, or its key is: its content with it.
        case lost
        // The image of a saved session is gone: nothing is lost.
        case savedAndGone
        // The image is there, but could not be attached again; the key stays, and a later lock tries
        // again.
        case unavailable(String)
        // Mounted elsewhere, and an unmount without force was refused there.
        case busy(process: String?)
        case stopped(String)
        case unknown(String)

        var description: String {
            switch self {
            case .mounted(let writable): writable ? "mounted" : "mounted read-only"
            case .unmounted: "unmounted"
            case .lost: "lost"
            case .savedAndGone: "saved and gone"
            case .unavailable(let reason), .stopped(let reason), .unknown(let reason): reason
            case .busy(let process): "busy (\(process ?? "unknown process"))"
            }
        }
    }

    // A volume mounted elsewhere is unmounted; an image someone ejected is attached again with the
    // passphrase, which only a session started by this run holds, unless it was saved, and mounted
    // read-only at the mount point, so nobody writes to it before a lock reads it; whoever wants it
    // writable remounts it. Only an image that is gone or a passphrase that is counts as lost: an
    // attach that fails keeps the session, and says why.
    private func bringBack(_ current: inout Session, force: Bool) async -> Presence {
        let state = await SessionDisk.state(&current.volume)
        if state != .detached { current.unavailable = nil }
        // Someone made a saved session's volume writable: what changes on it from now on is unsaved.
        if case .mounted(_, true) = state, current.saved {
            current.saved = false
            SessionDisk.save(current.record)
        }
        switch state {
        case .mounted, .unmounted, .detached: current.mountedElsewhere = false
        case .unknown: break
        }
        switch state {
        case .mounted(let path, let writable) where SessionDisk.samePath(path, SessionDisk.mountPath):
            return .mounted(writable: writable)
        case .mounted:
            let outcome = await SessionDisk.unmount(current.volume, force: force)
            current.mountedElsewhere = outcome != .unmounted
            switch outcome {
            case .unmounted: return .unmounted
            case .busy(let process): return .busy(process: process)
            case .stopped(let reason): return .stopped(reason)
            case .unverified(let reason), .failed(let reason): return .unknown(reason)
            }
        case .unmounted:
            return .unmounted
        case .unknown(let reason):
            return .unknown(reason)
        case .detached:
            guard !current.saved else { return .savedAndGone }
            guard let passphrase = current.passphrase, SessionDisk.imageExists else { return .lost }
            do {
                let volume = try await SessionDisk.attach(key: passphrase, .again(uuid: current.volume.uuid))
                current.unavailable = nil
                current.volume = volume
                SessionDisk.save(current.record)
                log.info("session image attached again")
                return .mounted(writable: false)
            } catch {
                log.error("session image not attached again: \(error.message, privacy: .public)")
                current.unavailable = error
                return .unavailable(error.message)
            }
        }
    }

    // At the mount point, writable unless saved; false when it is not so.
    private func remount(_ current: inout Session) async -> Bool {
        guard current.saved else {
            return await VaultWritableMount.run(current.record, save: SessionDisk.save) { await mountAtPoint(&current, readOnly: false) }
        }
        return await mountAtPoint(&current, readOnly: true)
    }

    // Hidden from Finder while read-only, and while a session from an earlier run has no passphrase:
    // ejected there, its image could not be attached again, and what it holds unsaved would be lost.
    private func mountAtPoint(_ current: inout Session, readOnly: Bool) async -> Bool {
        let hidden = readOnly || current.passphrase == nil
        switch await SessionDisk.state(&current.volume) {
        case .mounted(let path, let writable) where SessionDisk.samePath(path, SessionDisk.mountPath):
            if writable == !readOnly, SessionDisk.isBrowsable(current.volume) == !hidden { return true }
            guard await SessionDisk.unmount(current.volume, force: false) == .unmounted else { return false }
        case .mounted:
            guard await SessionDisk.unmount(current.volume, force: false) == .unmounted else { return false }
        case .unmounted:
            break
        case .detached, .unknown:
            return false
        }
        do {
            try await SessionDisk.mount(&current.volume, readOnly: readOnly, hidden: hidden)
            return true
        } catch {
            log.error("session volume not mounted again: \(error.message, privacy: .public)")
            return false
        }
    }

    // Back to writable after a save that failed, so the user can fix what the notice names.
    private func reopen(_ current: inout Session) async {
        current.saved = false
        if !(await remount(&current)) {
            closeBareMountPoint(current)
            notice(.readOnly)
        }
    }

    private func closeBareMountPoint(_ current: Session?) {
        if current.map({ SessionDisk.isMounted($0.volume) }) != true { SessionDisk.closeMountPoint() }
    }

    // A session taken over from an earlier run has no key in memory; it is asked for before the disk
    // is touched.
    private func recoverKey(_ current: inout Session) async -> Bool {
        guard let settings, current.vaultID == settings.vaultID else {
            notice(.notSaved(reason: String(localized: "The disk left by the last run holds another vault than the one set up.")))
            return false
        }
        guard let url = resolve(settings) else {
            notice(.notSaved(reason: String(localized: "The vault file is not found; locate it in the Cue Vault window."), detail: misplacedDetail))
            return false
        }
        let file: VaultDescriptor
        let header: VaultHeader
        do {
            file = try VaultFiles.open(url)
            header = try VaultHeader.parse(file).header
        } catch {
            notice(Self.unreadable(error))
            return false
        }
        guard header.vaultID == settings.vaultID else {
            notice(.notSaved(reason: Self.message(.differentVault)))
            return false
        }
        switch await key(for: file, header: header, fileName: url.lastPathComponent, prompt: .saveRecovered) {
        case .success(let key):
            current.header = header
            current.key = key
            return true
        case .failure(.cancelled):
            return false
        case .failure(let failure):
            notice(.notSaved(reason: Self.message(failure)))
            return false
        }
    }

    private var misplacedDetail: String? {
        status.misplaced ? Self.message(.fileMisplaced) : nil
    }

    private enum SaveOutcome {
        case saved
        // Nothing saved anywhere: the vault stays unlocked, and the caller posts the notice that says why.
        case failed(VaultNotice?)
    }

    // From the read-only volume. A "._" item the archive would leave out is not lost: the content is
    // not saved at all.
    private func save(_ current: inout Session) async -> SaveOutcome {
        guard let header = current.header, let key = current.key else { return .failed(nil) }
        let root: VaultDirectory
        let scan: VaultScan
        let started = ContinuousClock.now
        do {
            root = try SessionDisk.openMount(current.volume)
            scan = try VaultArchive.scan(root)
        } catch {
            return .failed(VaultNotice.archive(error))
        }
        log.debug("snapshot of \(scan.entries.count) entries: \((ContinuousClock.now - started).logSeconds, privacy: .public)")
        if let foreign = scan.foreignDotUnderscore.first { return .failed(.foreignDotUnderscore(foreign)) }
        let snapshot = VaultSnapshot(scan)
        if snapshot == current.snapshot {
            log.info("vault unchanged, nothing written")
            return .saved
        }
        let plan: VaultArchivePlan
        do {
            plan = try VaultArchive.plan(scan.entries)
        } catch {
            return .failed(VaultNotice.archive(error))
        }
        let url = settings.flatMap { resolve($0) }
        let base = VaultFiles.baseName(url ?? settings?.fileURL ?? URL(filePath: "vault.cuevault"))
        let staged: VaultStaged
        do {
            staged = try url.map(VaultFiles.stage(for:)) ?? VaultFiles.stageAside()
        } catch {
            return .failed(.notSaved(reason: Self.describe(error)))
        }
        let fileSize = VaultContainer.fileSize(archiveSize: plan.size)
        guard let free = VaultFiles.freeSpace(near: staged.directory), VaultSessionSizing.canStage(fileSize: fileSize, free: free) else {
            return .failed(.notSaved(reason: String(localized: "There is not enough free space on this Mac to write the vault file.")))
        }
        let sealed: SealedVault
        do {
            sealed = try writer.save(over: header, key: key, to: staged) { sealer in
                try VaultArchive.feed(plan.entries, into: VaultArchiveWriter(output: sealer)) {
                    try root.openFile(scan.entries[plan.sources[$0]].components)
                }
            }
            try staged.finish()
            _ = try SessionDisk.openMount(current.volume)
        } catch {
            log.error("vault content could not be sealed: \(Self.describe(error), privacy: .public)")
            return .failed(VaultNotice.archive(error))
        }
        guard VaultFiles.isValid(staged, sealed: sealed, archiveSize: plan.size) else {
            return .failed(.notSaved(reason: String(localized: "The new vault file did not check out after it was written.")))
        }
        let failure: VaultNotice?
        switch VaultLockTarget.decide(file: url, unlockMark: current.mark) {
        case .replace(let url, let expected):
            do {
                try VaultFiles.replace(url, with: staged, expected: expected)
                current.mark = VaultFileMark(sealed)
                current.header = sealed.header
                status.writtenAt = Date(timeIntervalSince1970: TimeInterval(sealed.header.writtenAt))
                log.info("vault written")
                failure = nil
            } catch VaultIOError.changedOnDisk {
                failure = conflictCopy(staged, beside: url, base: base)
            } catch {
                log.error("vault write failed: \(String(describing: error), privacy: .public)")
                failure = saveAside(staged, base: base, fileMissing: false, detail: Self.describe(error))
            }
        case .conflict(let url):
            failure = conflictCopy(staged, beside: url, base: base)
        case .aside:
            failure = saveAside(staged, base: base, fileMissing: true, detail: misplacedDetail)
        }
        if let failure { return .failed(failure) }
        current.snapshot = snapshot
        return .saved
    }

    // nil once written; else the notice of the failure, as of saveAside.
    private func conflictCopy(_ staged: VaultStaged, beside url: URL, base: String) -> VaultNotice? {
        let name = VaultFileNames.conflict(base: base, taken: VaultFiles.siblingNames(of: url))
        do {
            try VaultFiles.create(url.deletingLastPathComponent().appending(path: name), with: staged, writing: .conflictCopy)
            log.info("vault changed on disk since the unlock, conflict copy written")
            notice(.conflict(fileName: name))
            return nil
        } catch {
            log.error("vault conflict copy failed: \(String(describing: error), privacy: .public)")
            return saveAside(staged, base: base, fileMissing: false, detail: Self.describe(error))
        }
    }

    // A replacement or conflict copy that failed may have taken the staged file with it; then the
    // content is still only on the disk, and the vault stays unlocked. nil once saved aside; else the
    // notice of the failure.
    private func saveAside(_ staged: VaultStaged, base: String, fileMissing: Bool, detail: String?) -> VaultNotice? {
        guard staged.exists else {
            log.error("vault content not saved: the staged file is gone")
            return .notSaved(reason: String(localized: "The new vault file could not be written anywhere."), detail: detail)
        }
        do {
            let saved = try VaultFiles.saveAside(staged, base: base)
            log.error("vault content saved aside as \(saved.lastPathComponent, privacy: .public)")
            notice(.savedAside(fileName: saved.lastPathComponent, fileMissing: fileMissing, detail: detail))
            return nil
        } catch {
            log.error("vault content could not be saved anywhere: \(String(describing: error), privacy: .public)")
            return .notSaved(reason: Self.describe(error))
        }
    }

    private func end() {
        session = nil
        status.recovered = false
    }

    // A saved session's image someone ejected: nothing is lost, so the vault is locked.
    private func endSaved() {
        log.info("the disk of a saved session was ejected; the vault is locked")
        end()
        SessionDisk.deleteFiles()
        Task { await SessionDisk.clearQuickLookCache() }
    }

    // The image is gone, or detached with its key gone: nothing can bring it back.
    private func sessionLost() {
        log.error("session volume vanished without a lock")
        end()
        SessionDisk.deleteFiles()
        notice(.sessionLost)
        Task { await SessionDisk.clearQuickLookCache() }
    }

    // Any volume's unmount lands here. The session's volume gone from its mount point after the app
    // left it mounted there was unmounted or ejected by someone else — Finder's Eject, say — and that
    // means locking it: mounted or attached again read-only, saved and ejected as by any lock. The
    // app's own unmounts are over by now, the volume back or left unmounted by a failure that said so.
    // One a lock found mounted elsewhere and left there counts once it is gone from there too.
    private func checkVolume() async {
        guard let current = session, current.unavailable == nil else { return }
        if current.leftMounted {
            guard !SessionDisk.isMounted(current.volume) else { return }
        } else {
            guard current.mountedElsewhere else { return }
            let state = await VaultToolStep.$current.withValue(.checking) { () async -> SessionState in
                var volume = current.volume
                return await SessionDisk.state(&volume)
            }
            switch state {
            case .unmounted, .detached: break
            case .mounted, .unknown: return
            }
        }
        log.info("the vault's volume was unmounted or ejected by someone else; locking")
        _ = await doLock(.ejected, force: false)
    }

    // A volume that cannot be brought back now keeps the session and its key: the next lock or unlock
    // tries again.
    private func recheck() async {
        guard var current = session, !SessionDisk.isMounted(current.volume) else { return }
        let wasShown = status.mountPath != nil
        let presence = await bringBack(&current, force: false)
        switch presence {
        case .lost:
            sessionLost()
            settle()
            return
        case .savedAndGone:
            endSaved()
            settle()
            return
        case .mounted, .unmounted:
            if !(await remount(&current)) { log.error("session volume not mounted again") }
        case .unavailable(let reason):
            log.error("session image not available: \(reason, privacy: .public)")
            if wasShown { notice(.diskUnavailable(detail: reason)) }
        case .busy, .stopped, .unknown:
            log.error("session volume not brought back: \(presence.description, privacy: .public)")
        }
        closeBareMountPoint(current)
        session = current
        show()
    }

    private func doDiscardRecovered() async -> Result<Void, VaultFailure> {
        guard let current = session else { return .failure(.notRecovered) }
        guard current.passphrase == nil else { return .failure(.notRecovered) }
        setPhase(.locking)
        defer { settle() }
        guard await VaultToolStep.$current.withValue(.locking, operation: { await SessionDisk.remove(current.volume) }) else {
            noteMount()
            log.error("session from an earlier run not discarded")
            notice(.discardFailed)
            return .failure(.mount(String(localized: "The disk left by the last run could not be removed.")))
        }
        end()
        await SessionDisk.clearQuickLookCache()
        log.info("session from an earlier run discarded")
        return .success(())
    }

    // Only while the image cannot be attached, tried once more first: one that comes back is kept,
    // to be locked as usual. The image is deleted and the key dropped.
    private func doCloseWithoutSaving() async -> Result<Void, VaultFailure> {
        guard var current = session else { return .success(()) }
        guard current.unavailable != nil else { return .failure(.diskAvailable) }
        setPhase(.locking)
        defer { settle() }
        defer { noteMount() }
        let presence = await VaultToolStep.$current.withValue(.locking) { await bringBack(&current, force: false) }
        session = current
        switch presence {
        case .unavailable, .lost, .savedAndGone:
            break
        case .mounted, .unmounted:
            if !(await remount(&current)) { log.error("session volume not mounted again") }
            closeBareMountPoint(current)
            session = current
            return .failure(.diskAvailable)
        case .busy, .stopped, .unknown:
            return .failure(.diskAvailable)
        }
        guard SessionDisk.deleteFiles() else {
            log.error("session image not deleted; the session stays")
            return .failure(.mount(String(localized: "Its disk image could not be deleted.")))
        }
        end()
        await SessionDisk.clearQuickLookCache()
        log.error("vault closed without saving: its disk could not be attached again")
        return .success(())
    }

    // The key goes with the session; the image and its record stay for the next start, which deletes
    // them and posts the loss, as a notice posted now would not outlive the logout.
    private func doLockForPowerOff() async -> VaultLockOutcome {
        let outcome = await doLock(.powerOff, force: true)
        guard case .diskUnavailable = outcome else { return outcome }
        log.error("logout with the vault's disk not available: closed without saving")
        end()
        settle()
        await SessionDisk.clearQuickLookCache()
        return .closedWithoutSaving
    }

    // MARK: Password

    // From the vault file, in one pass: decrypted segment by segment straight into the new seal. While
    // unlocked, only a session with nothing unsaved on a file that has not changed since: the lock
    // that follows then writes under the new key.
    private func doChangePassword(current password: String, new: String) async -> Result<Void, VaultFailure> {
        guard let settings else { return .failure(.notConfigured) }
        guard VaultPassword.isAcceptableNew(new) else { return .failure(.weakPassword) }
        if let unlocked = session {
            guard let snapshot = unlocked.snapshot, let root = try? SessionDisk.openMount(unlocked.volume),
                  let scan = try? VaultArchive.scan(root), VaultSnapshot(scan) == snapshot
            else { return .failure(.unsavedChanges) }
        }
        setPhase(.working)
        defer { settle() }
        guard let url = resolve(settings) else { return .failure(notFound) }
        do {
            let file = try VaultFiles.open(url)
            let mark = try VaultFileMark(file)
            let header = try VaultHeader.parse(file).header
            guard header.vaultID == settings.vaultID else { return .failure(.differentVault) }
            if let unlocked = session, unlocked.mark != mark { return .failure(.changedOnDisk) }
            let key = try VaultContainer.unwrap(header, password: password)
            let staged = try VaultFiles.stage(for: url)
            let sealed = try writer.changePassword(of: header, to: new, output: staged) {
                try VaultContainer.decrypt(file, header: header, key: key, to: $0)
            }
            try staged.finish()
            guard let archiveSize = VaultContainer.archiveSize(fileSize: file.size), VaultFiles.isValid(staged, sealed: sealed, archiveSize: archiveSize)
            else { return .failure(.write(String(localized: "The new vault file did not check out after it was written."))) }
            try VaultFiles.replace(url, with: staged, expected: mark)
            keys?.store(sealed.key, vaultID: settings.vaultID)
            status.writtenAt = Date(timeIntervalSince1970: TimeInterval(sealed.header.writtenAt))
            if var unlocked = session {
                unlocked.header = sealed.header
                unlocked.key = sealed.key
                unlocked.mark = VaultFileMark(sealed)
                session = unlocked
                SessionDisk.save(unlocked.record)
            }
            log.info("vault password changed, new key")
            return .success(())
        } catch {
            return .failure(Self.failure(error))
        }
    }

    // MARK: Errors

    static func failure(_ error: any Error) -> VaultFailure {
        switch error {
        case let error as VaultFailure:
            return error
        case let error as VaultError:
            switch error {
            case .notAVault: return .notAVault
            case .unsupportedVersion: return .unsupportedVersion
            case .wrongPassword: return .wrongPassword
            case .badHeader, .corrupt, .badArchive, .staleKey: return .damaged
            }
        case let error as VaultIOError:
            switch error {
            case .notFound: return .notFound
            case .changedOnDisk: return .changedOnDisk
            case .read(let message): return .read(message)
            case .write(let message): return .write(message)
            case .notWritable(let googleDrive): return .folderNotWritable(googleDrive: googleDrive)
            }
        case let error as VaultStreamError:
            return .read(error.message)
        case VaultWriteError.weakPassword:
            return .weakPassword
        default:
            return .write(describe(error))
        }
    }

    // Never with a name from inside the vault: what it describes may be posted.
    static func describe(_ error: any Error) -> String {
        switch error {
        case VaultWriteError.archiveTooLarge: String(localized: "The vault's content is larger than the vault format holds.")
        case let error as VaultIOError: message(failure(error))
        case let error as VaultError: message(failure(error))
        case let error as VaultStreamError: error.message
        case let error as VaultDirectoryError: error.message
        case let error as SessionDiskError: error.message
        default: error.localizedDescription
        }
    }

    // A write or a create on the session's volume that ran out of room.
    static func isOutOfSpace(_ error: any Error) -> Bool {
        switch error {
        case VaultStreamError.system(let code, _): code == ENOSPC
        case VaultDirectoryError.system(let code, _): code == ENOSPC
        default: false
        }
    }

    static func unreadable(_ error: any Error) -> VaultNotice {
        .notSaved(
            reason: String(localized: "The vault file could not be read. If it is in Google Drive, make it available offline."),
            detail: describe(error)
        )
    }

    static func message(_ failure: VaultFailure) -> String {
        switch failure {
        case .cancelled: String(localized: "Cancelled.")
        case .notConfigured: String(localized: "No vault is set up.")
        case .stillUnlocked: String(localized: "Lock the vault first.")
        case .passwordsDiffer: String(localized: "The two passwords differ.")
        case .weakPassword: String(localized: "The password needs at least \(VaultPassword.minLength) characters.")
        case .invalidName: String(localized: "That name cannot be used for a file.")
        case .alreadyExists: String(localized: "A file of that name is already there.")
        case .folderNotWritable(true):
            String(localized: "Cue Vault cannot save into this folder. In Google Drive, choose My Drive or one of your own folders in it.")
        case .folderNotWritable(false): String(localized: "Cue Vault cannot save into this folder. Choose another one.")
        case .notFound: String(localized: "The vault file is not found.")
        case .notAVault: String(localized: "This file is not a vault.")
        case .unsupportedVersion: String(localized: "This vault was made by a newer version of the app.")
        case .damaged: String(localized: "The vault file is damaged.")
        case .wrongPassword: String(localized: "The password is wrong.")
        case .differentVault: String(localized: "This file is another vault.")
        case .changedOnDisk:
            String(localized: "The vault file changed on disk, so it was not overwritten. If the vault is unlocked, lock it first; then try again.")
        case .unsavedChanges: String(localized: "The unlocked vault holds changes not saved yet. Lock it first; then try again.")
        case .onVaultDisk:
            String(localized: "A vault file cannot be kept on the vault's own disk or in the folder that disk opens in. Choose a place elsewhere.")
        case .fileMisplaced:
            String(localized: "The vault file was moved onto the vault's own disk or into the folder that disk opens in, where it cannot stay. Move it elsewhere, then locate it.")
        case .spotlightIndexing:
            String(localized: "The vault was not unlocked: this Mac reports Spotlight indexing on for its disk, so nothing was put on it.")
        case .read(let message): String(localized: "The vault file could not be read: \(message)")
        case .write(let message): String(localized: "The vault file could not be written: \(message)")
        case .mount(let message): String(localized: "The vault's disk could not be set up: \(message)")
        case .noRoom: String(localized: "There is not enough free space on this Mac to unlock the vault. Free some space, then try again.")
        case .notRecovered: String(localized: "Only a vault left unlocked by an earlier run can be discarded.")
        case .mountFolderNotEmpty:
            String(localized: "The vault was not unlocked: the Mount folder inside Cue Vault's Session folder, where the vault's disk opens, is not empty, and the disk would hide what is in it. Show Folder opens it; move what is in it elsewhere, then unlock again.")
        case .diskAvailable: String(localized: "The vault's disk is available again, so nothing was thrown away. Lock the vault to save it.")
        }
    }
}
