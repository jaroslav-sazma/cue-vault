import Foundation

// Google Drive for desktop keeps each account under ~/Library/CloudStorage/GoogleDrive-<account>,
// whose root takes no files. The synced folder inside it is named in the user's language ("My
// Drive", "Můj disk"), so it is found as the one folder there the user can write into; Shared drives
// and Other computers are not writable either.
nonisolated enum VaultDriveFolder {
    struct Child: Equatable, Sendable {
        var name: String
        var writable: Bool
    }

    enum Write: Sendable {
        case newVault
        case replacement
        case conflictCopy
    }

    struct Refusal: Equatable, Sendable {
        var googleDrive: Bool
    }

    static let cloudStorage = "Library/CloudStorage"
    static let accountPrefix = "GoogleDrive-"
    static let knownNames = ["My Drive", "Můj disk"]

    static func accounts(_ names: [String]) -> [String] {
        names.filter { $0.hasPrefix(accountPrefix) }.sorted()
    }

    // The name of the child to default to, or nil when the account has no writable folder.
    static func choose(_ children: [Child]) -> String? {
        let writable = children.filter { $0.writable && !$0.name.hasPrefix(".") }.map(\.name).sorted()
        guard writable.count > 1 else { return writable.first }
        // The name as it is on disk, which may be decomposed.
        return knownNames.lazy.compactMap { known in writable.first { $0 == known } }.first ?? writable.first
    }

    // Under a File Provider domain, as Google Drive, Dropbox or OneDrive keep theirs.
    static func isInCloudStorage(_ path: String, home: String) -> Bool {
        relative(path, home: home) != nil
    }

    static func isInGoogleDrive(_ path: String, home: String) -> Bool {
        relative(path, home: home)?.hasPrefix(accountPrefix) == true
    }

    // access(2) also fails with ENOENT while Google Drive is not running and with EPERM; those are left
    // to the write, so that it reports the system's own text.
    static func refusal(accessErrno code: Int32, path: String, home: String) -> Refusal? {
        guard code == EACCES || code == EROFS else { return nil }
        return Refusal(googleDrive: isInGoogleDrive(path, home: home))
    }

    // The system's text for a permission refused in a File Provider folder names the account's root,
    // which tells someone creating a vault nothing; a replacement or a conflict copy keeps that text.
    static func refusal(after error: NSError, writing: Write, path: String, home: String) -> Refusal? {
        guard writing == .newVault, isPermissionDenied(error), isInCloudStorage(path, home: home) else { return nil }
        return Refusal(googleDrive: isInGoogleDrive(path, home: home))
    }

    // The innermost POSIX error decides; a Cocoa code alone counts only when none is underneath.
    static func isPermissionDenied(_ error: NSError) -> Bool {
        let chain = Array(sequence(first: error) { $0.userInfo[NSUnderlyingErrorKey] as? NSError }.prefix(8))
        if let posix = chain.last(where: { $0.domain == NSPOSIXErrorDomain }) {
            return posix.code == Int(EACCES) || posix.code == Int(EROFS)
        }
        return chain.contains {
            $0.domain == NSCocoaErrorDomain && ($0.code == NSFileWriteNoPermissionError || $0.code == NSFileWriteVolumeReadOnlyError)
        }
    }

    private static func relative(_ path: String, home: String) -> String? {
        let root = (home.hasSuffix("/") ? home : home + "/") + cloudStorage + "/"
        guard path.hasPrefix(root) else { return nil }
        let rest = String(path.dropFirst(root.count))
        return rest.isEmpty ? nil : rest
    }
}
