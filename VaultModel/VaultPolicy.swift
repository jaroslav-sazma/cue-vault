import Foundation

// What a replacement checks under its coordinated write: the file there is still the one the vault
// was unlocked from. Every write of a vault draws a new nonce_prefix, so the same length and the same
// header are the same write; a file that is gone or cannot be read there is another one.
nonisolated struct VaultFileMark: Codable, Equatable, Sendable {
    var size: Int
    var header: Data

    init(size: Int, header: Data) {
        self.size = size
        self.header = header
    }

    init(_ input: some VaultRandomInput) throws {
        size = input.size
        header = try input.read(at: 0, count: min(input.size, VaultContainer.headerSize))
    }

    init(_ sealed: SealedVault) {
        size = sealed.size
        header = sealed.header.bytes
    }
}

nonisolated enum VaultFileNames {
    static let fileExtension = "cuevault"

    // "trezor.cuevault" gives "trezor.conflict.cuevault", then "trezor.conflict 2.cuevault" and on.
    static func conflict(base: String, taken: Set<String>) -> String {
        var number = 1
        while true {
            let name = number == 1 ? "\(base).conflict.cuevault" : "\(base).conflict \(number).cuevault"
            if !taken.contains(name) { return name }
            number += 1
        }
    }

    // "trezor 20270115T080000Z.cuevault", then "trezor 20270115T080000Z 2.cuevault" and on.
    static func unsaved(base: String, at date: Date, taken: Set<String>) -> String {
        let stem = "\(base) \(stamp(date))"
        var number = 1
        while true {
            let name = number == 1 ? "\(stem).cuevault" : "\(stem) \(number).cuevault"
            if !taken.contains(name) { return name }
            number += 1
        }
    }

    static func stamp(_ date: Date) -> String {
        let c = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func two(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }
        return String(format: "%04d", c.year ?? 0) + two(c.month) + two(c.day) + "T" + two(c.hour) + two(c.minute)
            + two(c.second) + "Z"
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
}

// A notification stays in Notification Center and may show on the lock screen, so its text never
// names anything inside the vault; `detail` does, for the window and the alerts the user reads at the
// Mac.
nonisolated enum VaultNotice: Equatable, Sendable {
    // The unmount before saving was refused: nothing was written. `process` is the name of a program
    // that holds a file on the volume, when one was found.
    case busy(process: String?)
    case unsupportedItem(String)
    case unsavableName(String, tooLong: Bool)
    case fileTooLarge(String)
    // A "._" item that is no AppleDouble file: the archive leaves such names out, so it is not saved.
    case foreignDotUnderscore(String)
    case conflict(fileName: String)
    // The file is gone, or it is there but neither it nor a conflict copy could be written: the
    // changes went into the Unsaved folder.
    case savedAside(fileName: String, fileMissing: Bool, detail: String? = nil)
    case notSaved(reason: String, detail: String? = nil)
    case readOnly
    // The session's volume vanished and could not be brought back: what was not saved is lost.
    case sessionLost
    // The last session's image outlived its key, as after a restart: what it held unsaved is lost.
    case lastSessionLost
    // A start found a session image it could not confirm as its own, and left it alone.
    case leftAlone
    case spotlightIndexing
    // An unlock failed and its disk could not be removed.
    case unlockDiskLeft
    // Saved, but the disk could not be removed; the vault stays unlocked on its read-only disk.
    case diskLeft
    // The session's image could not be attached again; the key stays, and the next lock retries.
    // `detail` is what the attach answered.
    case diskUnavailable(detail: String?)
    // The disk an earlier run left could not be removed, so nothing was discarded.
    case discardFailed
    // The disk could not be confirmed as the session's own, so it was not touched.
    case unverified(saved: Bool)
    // The user stopped a disk tool that did not answer: the vault stays unlocked, its content on its
    // disk; `saved` once the content was written.
    case stopped(saved: Bool)

    static let unsavedFolder = "~/Library/Application Support/Cue Vault/Unsaved"

    // Also what an unlock that finds such a disk says.
    static let leftAloneBody = String(localized: "So that no other disk is ever changed, it was left as it is, and the vault does not unlock while it is there. Restarting the Mac removes it.")

    // What a lock refused for an open file says, in the notice and in the alerts that offer Lock
    // Anyway.
    static func openFile(_ process: String?) -> String {
        process.map { String(localized: "\($0) has a file from the vault open.") } ?? String(localized: "A file from the vault is open.")
    }

    // One delivered notice per kind: a repeat replaces the one before.
    var kind: String {
        switch self {
        case .busy: "busy"
        case .unsupportedItem: "unsupported-item"
        case .unsavableName: "unsavable-name"
        case .fileTooLarge: "file-too-large"
        case .foreignDotUnderscore: "dot-underscore"
        case .conflict: "conflict"
        case .savedAside: "saved-aside"
        case .notSaved: "not-saved"
        case .readOnly: "read-only"
        case .sessionLost: "session-lost"
        case .lastSessionLost: "last-session-lost"
        case .leftAlone: "left-alone"
        case .spotlightIndexing: "spotlight"
        case .unlockDiskLeft: "unlock-disk-left"
        case .diskLeft: "disk-left"
        case .diskUnavailable: "disk-unavailable"
        case .discardFailed: "discard-failed"
        case .unverified: "unverified"
        case .stopped: "tool-stopped"
        }
    }

    var text: LocalNoticeText {
        switch self {
        case .busy(let process):
            LocalNoticeText(
                title: String(localized: "Vault still unlocked"), subtitle: Self.openFile(process),
                body: String(localized: "Nothing was written. Close the file, then lock the vault again.")
            )
        case .unsupportedItem:
            LocalNoticeText(
                title: String(localized: "Vault not saved"), subtitle: String(localized: "It holds a link or an unsupported item."),
                body: String(localized: "The vault keeps only files and folders. The Cue Vault window names the item; remove it, then lock again.")
            )
        case .unsavableName(_, let tooLong):
            LocalNoticeText(
                title: String(localized: "Vault not saved"),
                subtitle: tooLong ? String(localized: "It holds a name that is too long.") : String(localized: "It holds a name the vault cannot keep."),
                body: String(localized: "The Cue Vault window names the item; rename it, then lock the vault again.")
            )
        case .fileTooLarge:
            LocalNoticeText(
                title: String(localized: "Vault not saved"), subtitle: String(localized: "It holds a file that is too large."),
                body: String(localized: "The Cue Vault window names the file; move it off the vault's disk or split it, then lock the vault again.")
            )
        case .foreignDotUnderscore:
            LocalNoticeText(
                title: String(localized: "Vault not saved"), subtitle: String(localized: "It holds an item it cannot keep, a name starting with “._”."),
                body: String(localized: "The vault takes such names for files macOS makes for itself. The Cue Vault window names the item; rename or remove it, then lock again.")
            )
        case .conflict(let fileName):
            LocalNoticeText(
                title: String(localized: "Vault changed elsewhere"), subtitle: String(localized: "Your changes are in \(fileName)."),
                body: String(localized: "The vault file changed after you unlocked it, so your changes went into a copy beside it.")
            )
        case .savedAside(let fileName, true, _):
            LocalNoticeText(
                title: String(localized: "Vault file not found"), subtitle: String(localized: "Your changes are in Cue Vault's Unsaved folder."),
                body: String(localized: "They were saved as \(fileName) in \(Self.unsavedFolder). Locate the vault file in the Cue Vault window.")
            )
        case .savedAside(let fileName, false, _):
            LocalNoticeText(
                title: String(localized: "Vault file not written"), subtitle: String(localized: "Your changes are in Cue Vault's Unsaved folder."),
                body: String(localized: "The vault file could not be written, so they were saved as \(fileName) in \(Self.unsavedFolder).")
            )
        case .notSaved(let reason, _):
            LocalNoticeText(
                title: String(localized: "Vault not saved"), subtitle: reason, body: String(localized: "The vault stays unlocked; lock it again to retry.")
            )
        case .readOnly:
            LocalNoticeText(
                title: String(localized: "Vault is read-only"), subtitle: "",
                body: String(localized: "After a save that failed, its disk could not be made writable again. Lock the vault to retry.")
            )
        case .sessionLost:
            LocalNoticeText(
                title: String(localized: "Vault closed without saving"), subtitle: "",
                body: String(localized: "The vault's disk image was removed and could not be attached again, so the changes not yet saved are lost.")
            )
        case .lastSessionLost:
            LocalNoticeText(
                title: String(localized: "Last session's changes lost"), subtitle: "",
                body: String(localized: "The Mac restarted or Cue Vault stopped while the vault was unlocked; changes since that unlock were not saved. The vault file holds the version from before.")
            )
        case .leftAlone:
            LocalNoticeText(
                title: String(localized: "Vault's disk left alone"), subtitle: String(localized: "The last session's disk could not be confirmed as the vault's own."),
                body: Self.leftAloneBody
            )
        case .spotlightIndexing:
            LocalNoticeText(
                title: String(localized: "Vault not unlocked"), subtitle: String(localized: "Spotlight would index it."),
                body: String(localized: "This Mac reports Spotlight indexing on for the vault's disk, so nothing was put on it.")
            )
        case .unlockDiskLeft:
            LocalNoticeText(
                title: String(localized: "Vault not unlocked"), subtitle: String(localized: "Its disk could not be removed."),
                body: String(localized: "The disk holds nothing to save. The next start or unlock removes it; restarting the Mac does too.")
            )
        case .diskLeft:
            LocalNoticeText(
                title: String(localized: "Vault saved, disk left"), subtitle: String(localized: "Its disk could not be removed."),
                body: String(localized: "Your changes are written. The vault stays unlocked on its disk, read-only now; lock it again to remove the disk.")
            )
        case .diskUnavailable:
            LocalNoticeText(
                title: String(localized: "Vault still unlocked"), subtitle: String(localized: "Its disk is not available right now."),
                body: String(localized: "Its disk image could not be attached again, so nothing was written; your changes stay in it, and Cue Vault keeps its key. Lock the vault again to retry. Should the disk never come back, Close Without Saving… in the Cue Vault window ends the session.")
            )
        case .discardFailed:
            LocalNoticeText(
                title: String(localized: "Changes not discarded"), subtitle: String(localized: "The disk left by the last run could not be removed."),
                body: String(localized: "The vault stays unlocked from the last session, with its changes. Discard them again to retry, or save and lock it.")
            )
        case .unverified(let saved):
            LocalNoticeText(
                title: saved ? String(localized: "Vault saved, disk left") : String(localized: "Vault not saved"),
                subtitle: String(localized: "Its disk could not be confirmed as the vault's own."),
                body: saved
                    ? String(localized: "Your changes are written. So that no other disk is ever changed, the disk was not touched; the vault stays unlocked. Lock it again to retry.")
                    : String(localized: "So that no other disk is ever changed, nothing was done to it, and the vault stays unlocked. Lock it again to retry.")
            )
        case .stopped(let saved):
            LocalNoticeText(
                title: String(localized: "Vault still unlocked"), subtitle: String(localized: "You stopped the disk tool it was waiting for."),
                body: saved
                    ? String(localized: "Everything is saved. Lock the vault again to finish.")
                    : String(localized: "Nothing was written yet, and its content is still on its disk. Lock the vault again to retry.")
            )
        }
    }

    var detail: String? {
        switch self {
        case .unsupportedItem(let path):
            String(localized: "“\(path)” is a link, an alias or another item that is neither a file nor a folder.")
        case .unsavableName(let path, let tooLong):
            tooLong ? String(localized: "The path “\(path)” is too long for the vault.") : String(localized: "The name “\(path)” cannot go into the vault.")
        case .fileTooLarge(let path):
            String(localized: "The file “\(path)” is too large for the vault — a file in it must be smaller than 8 GiB.")
        case .foreignDotUnderscore(let path):
            String(localized: "“\(path)” starts with “._” but is not one of the files macOS makes for itself.")
        case .notSaved(_, let detail), .savedAside(_, _, let detail), .diskUnavailable(let detail):
            detail
        default:
            nil
        }
    }

    // What reading the volume's content ran into; names stay in the notice's detail.
    static func archive(_ error: any Error) -> VaultNotice {
        switch error {
        case VaultWriteError.archiveTooLarge:
            .notSaved(reason: String(localized: "The vault's content is larger than the vault format holds."))
        case let error as VaultDirectoryError: .notSaved(reason: error.message)
        case let error as VaultStreamError: .notSaved(reason: error.message)
        case VaultWriteError.unsupportedItem(let path): .unsupportedItem(path)
        case VaultWriteError.pathTooLong(let path): .unsavableName(path, tooLong: true)
        case VaultWriteError.fileTooLarge(let path): .fileTooLarge(path)
        case VaultWriteError.invalidPath(let path), VaultWriteError.duplicatePath(let path),
             VaultWriteError.missingParent(let path), VaultWriteError.directoryWithContent(let path):
            .unsavableName(path, tooLong: false)
        default: .notSaved(reason: String(localized: "A file in the vault could not be read."), detail: error.localizedDescription)
        }
    }
}
