import AppKit
import UniformTypeIdentifiers

// Choosing and opening vault files: a double-click in Finder, Open Existing Vault…, Open Vault…,
// Change Location… and Locate Vault…. Called from views, menus and the app delegate
// alike, also while no window is open, so it asks with app-modal alerts and panels rather than
// through a view, and each flow keeps the app running until it ends.
enum VaultFileFlow {
    enum Origin {
        case finder
        case openExisting
        case changeLocation
    }

    // Resolved by extension, so the panel filters even before Launch Services knows the exported type.
    static var fileType: UTType {
        UTType(filenameExtension: VaultFileNames.fileExtension, conformingTo: .data) ?? UTType(exportedAs: "app.cue.vault.container")
    }

    static let defaultFileName = "vault.cuevault"

    // The synced folder of the first Google Drive account that has one (VaultDriveFolder), else the
    // home folder; never an account's root, which takes no files.
    nonisolated static var defaultFolder: URL {
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser
        let storage = home.appending(path: VaultDriveFolder.cloudStorage, directoryHint: .isDirectory)
        let names = (try? files.contentsOfDirectory(atPath: storage.path(percentEncoded: false))) ?? []
        for account in VaultDriveFolder.accounts(names) {
            let root = storage.appending(path: account, directoryHint: .isDirectory)
            let children = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
            let candidates = children
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
                .map { VaultDriveFolder.Child(name: $0.lastPathComponent, writable: VaultFiles.acceptsNewFiles($0)) }
            if let name = VaultDriveFolder.choose(candidates) { return root.appending(path: name, directoryHint: .isDirectory) }
        }
        return home
    }

    static func take(_ url: URL, from origin: Origin, vault: VaultController) async {
        await vault.during { await taking(url, from: origin, vault: vault) }
    }

    // Before a vault is set up this is Open Existing Vault…; once one is, the file is taken as if it
    // was double-clicked.
    static func openVault(_ vault: VaultController) async {
        await vault.during {
            guard let url = chooseVault(message: String(localized: "Choose the vault file to open."), prompt: String(localized: "Open")) else { return }
            await taking(url, from: vault.isConfigured ? .finder : .openExisting, vault: vault)
        }
    }

    private static func taking(_ url: URL, from origin: Origin, vault: VaultController) async {
        let header: VaultHeader
        switch await peek(url) {
        case .success(let value): header = value
        case .failure(let failure):
            await report(failure, vault: vault)
            return
        }
        let name = url.lastPathComponent
        let opensAfter = origin == .finder
        let configured = await vault.configured()
        // A file on the vault's own disk is never taken for the vault itself; one of the configured
        // vault may still stand for unlocking it.
        let forbidden = VaultFiles.isForbidden(url)
        if forbidden, origin != .finder || header.vaultID != configured?.vaultID {
            await report(.onVaultDisk, vault: vault)
            return
        }
        guard let configured else {
            if origin == .finder {
                guard confirm(
                    String(localized: "Open “\(name)” as your vault?"),
                    text: String(localized: "Cue Vault then uses this file as your vault and asks for its master password."),
                    button: String(localized: "Open Vault")
                ) else { return }
            }
            await adopt(url, vault: vault, unlockAfter: opensAfter)
            return
        }
        guard header.vaultID == configured.vaultID else {
            guard confirm(
                String(localized: "Use “\(name)” as your vault instead?"),
                text: String(localized: "This file holds another vault than “\(configured.fileURL.lastPathComponent)”. Your current vault is locked first; its file stays where it is, and opening it again switches back."),
                button: String(localized: "Use This Vault")
            ) else { return }
            guard await !lock(vault).keptUnlocked else { return }
            await adopt(url, vault: vault, unlockAfter: opensAfter)
            return
        }
        if origin == .finder {
            let current = VaultFiles.resolve(configured).url
            if current.map({ sameFile($0, url) }) == true {
                await unlock(vault)
                return
            }
            switch askAboutCopy(name: name, current: current ?? configured.fileURL, onVaultDisk: forbidden) {
            case .unlockYours:
                await unlock(vault)
                return
            case .useThis:
                break
            case .cancel:
                return
            }
        }
        switch await vault.relocate(to: url, checkingKey: !opensAfter) {
        case .success:
            if opensAfter { await unlock(vault) }
        case .failure(let failure):
            await report(failure, vault: vault)
        }
    }

    static func unlock(_ vault: VaultController) async {
        await vault.during {
            switch await vault.unlock() {
            case .success: break
            case .failure(.notFound): await locate(vault, misplaced: false)
            case .failure(.fileMisplaced): await locate(vault, misplaced: true)
            case .failure(.mountFolderNotEmpty): await mountFolderNotEmpty(vault)
            case .failure(let failure): await report(failure, vault: vault)
            }
        }
    }

    // A lock the user asked for: a file held open is answered with Lock Anyway or Cancel, a disk that
    // cannot be attached with Keep Unlocked or Close Without Saving….
    @discardableResult
    static func lock(_ vault: VaultController) async -> VaultLockOutcome {
        await vault.during {
            var outcome = await vault.lock()
            if case .busy(let process) = outcome, lockAnyway(process) { outcome = await vault.lockAnyway() }
            if case .diskUnavailable(let reason) = outcome, await diskUnavailable(reason, vault: vault) { return .closedWithoutSaving }
            return outcome
        }
    }

    // True once the session was closed.
    private static func diskUnavailable(_ reason: String, vault: VaultController) async -> Bool {
        await Task.yield()
        let alert = NSAlert()
        alert.messageText = UnavailableText.title
        alert.informativeText = "\(UnavailableText.body)\n\n\(reason)"
        alert.addButton(withTitle: String(localized: "Keep Unlocked"))
        alert.addButton(withTitle: String(localized: "Close Without Saving…"))
        if vault.status.mountFolderNotEmpty { alert.addButton(withTitle: String(localized: "Show Folder")) }
        switch show(alert) {
        case .alertSecondButtonReturn:
            return await closeWithoutSaving(vault)
        case .alertThirdButtonReturn:
            await vault.showMountFolder()
            return false
        default:
            return false
        }
    }

    // True once the session was closed.
    @discardableResult
    static func closeWithoutSaving(_ vault: VaultController) async -> Bool {
        await vault.during {
            let alert = NSAlert()
            alert.messageText = String(localized: "Close the vault without saving?")
            alert.informativeText = String(localized: "Its disk image cannot be attached again, so the changes made since you unlocked the vault cannot be written into the vault file and are lost. Cue Vault deletes that image and forgets its key; the vault file keeps the version from before. If the disk may still come back, Cancel keeps the vault unlocked, and Lock tries again.")
            alert.addButton(withTitle: String(localized: "Close Without Saving")).hasDestructiveAction = true
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard show(alert) == .alertFirstButtonReturn else { return false }
            switch await vault.closeWithoutSaving() {
            case .success:
                return true
            case .failure(let failure):
                await report(failure, vault: vault)
                return false
            }
        }
    }

    private static func mountFolderNotEmpty(_ vault: VaultController) async {
        let alert = NSAlert()
        alert.messageText = String(localized: "The Mount folder is not empty")
        alert.informativeText = vault.message(for: .mountFolderNotEmpty)
        alert.addButton(withTitle: String(localized: "Show Folder"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        if show(alert) == .alertFirstButtonReturn { await vault.showMountFolder() }
    }

    static func lockAnyway(_ process: String?) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Files from the vault are open")
        let effect = process.map {
            String(localized: "Close the file, then lock again, or lock anyway: Lock Anyway closes the vault's files for \($0), and changes not saved in \($0) are lost.")
        } ?? String(localized: "Close the file, then lock again, or lock anyway: Lock Anyway closes the vault's files for that app, and changes not saved in it are lost.")
        alert.informativeText = String(localized: "\(VaultNotice.openFile(process)) Nothing was written yet.\n\n\(effect)")
        alert.addButton(withTitle: String(localized: "Lock Anyway")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        return show(alert) == .alertFirstButtonReturn
    }

    // A session an earlier run of the app left unlocked, offered once at the start; the main window
    // keeps offering it.
    static func offerRecovered(_ vault: VaultController) async {
        await vault.during {
            let alert = NSAlert()
            let saved = vault.status.recoveredSaved
            alert.messageText = saved ? RecoveredText.savedTitle : RecoveredText.title
            alert.informativeText = saved
                ? RecoveredText.saved
                : String(localized: "\(RecoveredText.unsaved) Not Now leaves it unlocked and writable, to save or discard later.\n\n\(RecoveredText.hidden)")
            alert.addButton(withTitle: saved ? String(localized: "Lock") : String(localized: "Save and Lock"))
            if !saved { alert.addButton(withTitle: String(localized: "Discard Changes…")) }
            alert.addButton(withTitle: String(localized: "Not Now"))
            let answer = show(alert)
            guard vault.status.recovered, vault.status.phase == .unlocked else { return }
            switch answer {
            case .alertFirstButtonReturn: await lock(vault)
            case .alertSecondButtonReturn where !saved: await discardRecovered(vault)
            default: break
            }
        }
    }

    static func discardRecovered(_ vault: VaultController) async {
        await vault.during {
            let alert = NSAlert()
            alert.messageText = String(localized: "Discard the last session's changes?")
            alert.informativeText = String(localized: "The vault is locked without saving: what changed in it since it was unlocked in the last session is lost, and files other apps have open from it are closed. The vault file keeps the version from before.")
            alert.addButton(withTitle: String(localized: "Discard Changes")).hasDestructiveAction = true
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard show(alert) == .alertFirstButtonReturn, vault.status.recovered, !vault.status.recoveredSaved,
                  vault.status.phase == .unlocked
            else { return }
            // A disk that could not be removed is reported by a notice.
            if case .failure(.notRecovered) = await vault.discardRecovered() { await report(.notRecovered, vault: vault) }
        }
    }

    static func report(_ failure: VaultFailure, vault: VaultController) async {
        guard failure != .cancelled else { return }
        await vault.during {
            let alert = NSAlert()
            alert.messageText = vault.message(for: failure)
            show(alert)
        }
    }

    static func chooseVault(message: String, prompt: String, in folder: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [fileType]
        panel.message = message
        panel.prompt = prompt
        panel.directoryURL = folder ?? defaultFolder
        NSApplication.shared.activate()
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseFolder(from folder: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose the folder for the vault file, best one that Google Drive syncs.")
        panel.prompt = String(localized: "Choose")
        panel.directoryURL = folder
        NSApplication.shared.activate()
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func changeLocation(_ vault: VaultController, title: String) async {
        await vault.during {
            let folder = vault.status.filePath.map { URL(filePath: $0).deletingLastPathComponent() }
            guard let url = chooseVault(message: title, prompt: String(localized: "Choose"), in: folder) else { return }
            await taking(url, from: .changeLocation, vault: vault)
        }
    }

    private static func adopt(_ url: URL, vault: VaultController, unlockAfter: Bool) async {
        switch await vault.adoptAsking(url) {
        case .success:
            if unlockAfter { await unlock(vault) }
        case .failure(let failure):
            await report(failure, vault: vault)
        }
    }

    private static func locate(_ vault: VaultController, misplaced: Bool) async {
        let alert = NSAlert()
        alert.messageText = String(localized: "The vault file is not found")
        if misplaced {
            alert.informativeText = vault.message(for: .fileMisplaced)
        } else if let place = vault.status.placeAway, let path = vault.status.filePath {
            alert.informativeText = PlaceAwayText.body(place, fileName: URL(filePath: path).lastPathComponent)
        } else if let path = vault.status.filePath {
            alert.informativeText = VaultFiles.place(of: path)?.googleDrive == true
                ? String(localized: "It was at \(path). If you moved or renamed it, locate it. If it was deleted, restore it from the trash or the version history in Google Drive.")
                : String(localized: "It was at \(path). If you moved or renamed it, locate it. If it was deleted, restore it from the trash.")
        } else {
            alert.informativeText = String(localized: "If you moved or renamed it, locate it. If it was deleted, restore it from the trash.")
        }
        alert.addButton(withTitle: String(localized: "Locate Vault…"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        if show(alert) == .alertFirstButtonReturn {
            await changeLocation(vault, title: String(localized: "Find your vault file."))
        }
    }

    // The vault file gone behind the app's back, found at a start or an activation.
    static func fileGone(_ found: VaultFileAlert, path: String, vault: VaultController) async {
        await vault.during {
            let file = URL(filePath: path)
            let name = file.lastPathComponent
            let alert = NSAlert()
            switch found {
            case .gone:
                let folder = file.deletingLastPathComponent().path(percentEncoded: false)
                alert.messageText = String(localized: "The vault file is gone")
                alert.informativeText = VaultFiles.place(of: path)?.googleDrive == true
                    ? String(localized: "“\(name)” is no longer in \(folder). If you moved or renamed it, locate it. If it was deleted, restore it from the trash or the version history in Google Drive; if you no longer need the vault, remove it from Cue Vault.")
                    : String(localized: "“\(name)” is no longer in \(folder). If you moved or renamed it, locate it. If it was deleted, restore it from the trash; if you no longer need the vault, remove it from Cue Vault.")
                alert.addButton(withTitle: String(localized: "Locate Vault…"))
                alert.addButton(withTitle: String(localized: "Remove from Cue Vault…"))
            case .placeAway(let place):
                alert.messageText = PlaceAwayText.title(place)
                alert.informativeText = PlaceAwayText.body(place, fileName: name)
                alert.addButton(withTitle: String(localized: "Locate Vault…"))
            }
            alert.addButton(withTitle: String(localized: "Not Now")).keyEquivalent = "\u{1b}"
            switch show(alert) {
            case .alertFirstButtonReturn:
                await changeLocation(vault, title: String(localized: "Find your vault file."))
            case .alertSecondButtonReturn where found == .gone:
                await remove(vault)
            default:
                break
            }
        }
    }

    // Forget This Vault… under another name: the key and the settings go, nothing else.
    static func remove(_ vault: VaultController) async {
        await vault.during {
            let name = vault.status.fileName ?? ""
            let alert = NSAlert()
            alert.messageText = String(localized: "Remove “\(name)” from Cue Vault?")
            alert.informativeText = String(localized: "Cue Vault stops using this vault and removes its key from this Mac. Nothing else is deleted. Should the file turn up again, open it with Open Existing Vault… in the Cue Vault window.")
            alert.addButton(withTitle: String(localized: "Remove")).hasDestructiveAction = true
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard show(alert) == .alertFirstButtonReturn else { return }
            if case .failure(let failure) = await vault.forget() { await report(failure, vault: vault) }
        }
    }

    private enum CopyChoice {
        case useThis, unlockYours, cancel
    }

    private static func askAboutCopy(name: String, current: URL, onVaultDisk: Bool) -> CopyChoice {
        let alert = NSAlert()
        alert.messageText = String(localized: "“\(name)” is a copy of your vault")
        let kept = String(localized: "Your vault is kept in \(current.path(percentEncoded: false)).")
        if onVaultDisk {
            alert.informativeText = String(localized: "\(kept) This file is on the vault's own disk, where a vault file cannot stay.")
            alert.addButton(withTitle: String(localized: "Unlock Your Vault"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            return show(alert) == .alertFirstButtonReturn ? .unlockYours : .cancel
        }
        // The file the user opened comes first, so that Return opens it rather than the vault.
        alert.informativeText = String(localized: "\(kept) This file holds the same vault, perhaps in another version — a conflict copy, one from Cue Vault's Unsaved folder or a copy you made.")
        alert.addButton(withTitle: String(localized: "Use This File Instead"))
        alert.addButton(withTitle: String(localized: "Unlock Your Vault"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return switch show(alert) {
        case .alertFirstButtonReturn: .useThis
        case .alertSecondButtonReturn: .unlockYours
        default: .cancel
        }
    }

    private static func confirm(_ title: String, text: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: String(localized: "Cancel"))
        return show(alert) == .alertFirstButtonReturn
    }

    // The app may not be active when Finder hands it a file, so the alert would open behind.
    @discardableResult
    private static func show(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApplication.shared.activate()
        return alert.runModal()
    }

    private static func sameFile(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
            == b.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
    }

    // Only the header is read, off the main thread: Google Drive downloads a file that is not kept
    // offline before the first byte comes.
    private nonisolated static func peek(_ url: URL) async -> Result<VaultHeader, VaultFailure> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result: Result<VaultHeader, VaultFailure>
                if let prefix = VaultFiles.header(of: url) {
                    do {
                        result = .success(try VaultHeader.peek(prefix))
                    } catch {
                        result = .failure(VaultEngine.failure(error))
                    }
                } else {
                    result = .failure(.notFound)
                }
                continuation.resume(returning: result)
            }
        }
    }
}

// The alert at the start and the window's row say the same.
enum RecoveredText {
    static let title = String(localized: "Cue Vault was not closed properly")
    static let unsaved = String(localized: "The vault is still unlocked from the last session. Save and Lock writes its changes into the vault file and locks it; Discard Changes locks it without them, and the vault file keeps the version from before.")
    static let hidden = String(localized: "Until then its disk is hidden from Finder, as ejecting it there would lose what is unsaved: its key went with the last session.")
    static let savedTitle = String(localized: "The vault's disk was left attached")
    static let saved = String(localized: "The last session saved the vault, but its disk could not be removed, and it was left read-only. Lock removes it; nothing is lost.")
}

// The alerts and the window's row say the same.
enum PlaceAwayText {
    static func title(_ place: VaultFilePlace) -> String {
        place.googleDrive ? String(localized: "Google Drive's folder is not available") : String(localized: "The vault file's place is not available")
    }

    static func short(_ place: VaultFilePlace) -> String {
        place.googleDrive
            ? String(localized: "Google Drive's folder is not available. Is Google Drive running?")
            : String(localized: "\(place.root) is not available right now.")
    }

    static func body(_ place: VaultFilePlace, fileName: String) -> String {
        place.googleDrive
            ? String(localized: "Is Google Drive running? “\(fileName)” is kept in Google Drive, and its folder on this Mac is missing or empty, as happens while Google Drive for desktop is not running or is signed out. Start it and sign in, and Cue Vault finds the vault again.")
            : String(localized: "“\(fileName)” is kept in \(place.root), which is missing or empty on this Mac right now, as happens while a disk is not connected or the app that provides the folder is not running. Connect it or start it, and Cue Vault finds the vault again.")
    }
}

// The alert of a lock and the window's row say the same.
enum UnavailableText {
    static let title = String(localized: "The vault's disk is not available")
    static let body = String(localized: "Its disk image could not be attached again, so nothing was written: your changes stay in it, and Lock tries again. Should it never come back, Close Without Saving… ends the session without them.")
}

extension VaultStatus {
    var label: String {
        if fileMissing && phase == .locked { return String(localized: "Vault file not found") }
        return switch phase {
        case .notConfigured: String(localized: "Not set up")
        case .locked: String(localized: "Locked")
        case .unlocking: String(localized: "Unlocking…")
        case .unlocked: recovered ? String(localized: "Unlocked from the last session") : diskUnavailable ? String(localized: "Unlocked, its disk not available") : String(localized: "Unlocked")
        case .locking: String(localized: "Locking…")
        case .working: String(localized: "Updating…")
        }
    }
}
