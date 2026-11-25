import Foundation
import Testing

private typealias Child = VaultDriveFolder.Child

@Suite("Default folder in Google Drive")
struct VaultDriveFolderTests {
    @Test("only the accounts of Google Drive count, in a fixed order")
    func accounts() {
        let names = ["OneDrive-Personal", "GoogleDrive-b@example.com", ".DS_Store", "GoogleDrive-a@example.com"]
        #expect(VaultDriveFolder.accounts(names) == ["GoogleDrive-a@example.com", "GoogleDrive-b@example.com"])
    }

    @Test("the one writable folder is the synced one, whatever its language", arguments: ["My Drive", "Můj disk", "Mi unidad", "Meine Ablage"])
    func oneWritable(_ name: String) {
        let children = [Child(name: "Shared drives", writable: false), Child(name: name, writable: true), Child(name: "Other computers", writable: false)]
        #expect(VaultDriveFolder.choose(children) == name)
    }

    @Test("a decomposed name on disk still counts as a known one and comes back as it is on disk")
    func decomposed() {
        let onDisk = "Mu\u{030A}j disk"
        let children = [Child(name: onDisk, writable: true), Child(name: "Archiv", writable: true)]
        #expect(VaultDriveFolder.choose(children).map { Array($0.unicodeScalars) } == Array(onDisk.unicodeScalars))
    }

    @Test("among several writable folders a known name wins, else the first in order")
    func several() {
        #expect(VaultDriveFolder.choose([Child(name: "Zeta", writable: true), Child(name: "My Drive", writable: true)]) == "My Drive")
        #expect(VaultDriveFolder.choose([Child(name: "Zeta", writable: true), Child(name: "Alpha", writable: true)]) == "Alpha")
    }

    @Test("no writable folder, or only a hidden one, gives none, never the read-only root")
    func none() {
        #expect(VaultDriveFolder.choose([]) == nil)
        #expect(VaultDriveFolder.choose([Child(name: "Shared drives", writable: false), Child(name: "Other computers", writable: false)]) == nil)
        #expect(VaultDriveFolder.choose([Child(name: ".Trash", writable: true)]) == nil)
    }

    @Test("a folder counts as in CloudStorage and in Google Drive only beneath the user's own")
    func places() {
        let home = "/Users/someone"
        let drive = "/Users/someone/Library/CloudStorage/GoogleDrive-a@example.com"
        #expect(VaultDriveFolder.isInGoogleDrive(drive, home: home))
        #expect(VaultDriveFolder.isInGoogleDrive(drive + "/My Drive/Keys", home: home + "/"))
        #expect(VaultDriveFolder.isInCloudStorage("/Users/someone/Library/CloudStorage/Dropbox/Vault", home: home))
        #expect(!VaultDriveFolder.isInGoogleDrive("/Users/someone/Library/CloudStorage/Dropbox/Vault", home: home))
        #expect(!VaultDriveFolder.isInCloudStorage("/Users/someone/Library/CloudStorage", home: home))
        #expect(!VaultDriveFolder.isInCloudStorage("/Users/someone/Documents", home: home))
        #expect(!VaultDriveFolder.isInCloudStorage("/Users/other/Library/CloudStorage/GoogleDrive-a@example.com", home: home))
    }

    private static let home = "/Users/someone"
    private static let drive = "/Users/someone/Library/CloudStorage/GoogleDrive-a@example.com"

    @Test("a folder that access(2) refuses is turned down only for a permission or a read-only volume")
    func accessRefusal() {
        #expect(VaultDriveFolder.refusal(accessErrno: EACCES, path: Self.drive, home: Self.home) == .init(googleDrive: true))
        #expect(VaultDriveFolder.refusal(accessErrno: EROFS, path: "/Volumes/Disk", home: Self.home) == .init(googleDrive: false))
        #expect(VaultDriveFolder.refusal(accessErrno: ENOENT, path: Self.drive + "/My Drive", home: Self.home) == nil)
        #expect(VaultDriveFolder.refusal(accessErrno: EPERM, path: Self.drive, home: Self.home) == nil)
        #expect(VaultDriveFolder.refusal(accessErrno: EIO, path: Self.drive, home: Self.home) == nil)
    }

    @Test("a refused permission names the folder only for a new vault in a File Provider location")
    func writeRefusal() {
        let denied = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)),
        ])
        let file = Self.drive + "/vault.cuevault"
        #expect(VaultDriveFolder.refusal(after: denied, writing: .newVault, path: file, home: Self.home) == .init(googleDrive: true))
        #expect(VaultDriveFolder.refusal(after: denied, writing: .newVault, path: "/Users/someone/Library/CloudStorage/Dropbox/vault.cuevault", home: Self.home) == .init(googleDrive: false))
        #expect(VaultDriveFolder.refusal(after: denied, writing: .replacement, path: file, home: Self.home) == nil)
        #expect(VaultDriveFolder.refusal(after: denied, writing: .conflictCopy, path: file, home: Self.home) == nil)
        #expect(VaultDriveFolder.refusal(after: denied, writing: .newVault, path: "/Users/someone/Documents/vault.cuevault", home: Self.home) == nil)
    }

    @Test("only EACCES and EROFS count as a refused permission, decided by the innermost POSIX error")
    func permissionDenied() {
        func cocoa(_ code: Int, _ underlying: NSError? = nil) -> NSError {
            NSError(domain: NSCocoaErrorDomain, code: code, userInfo: underlying.map { [NSUnderlyingErrorKey: $0] } ?? [:])
        }
        func posix(_ code: Int32) -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        #expect(VaultDriveFolder.isPermissionDenied(posix(EACCES)))
        #expect(VaultDriveFolder.isPermissionDenied(posix(EROFS)))
        #expect(!VaultDriveFolder.isPermissionDenied(posix(EPERM)))
        #expect(!VaultDriveFolder.isPermissionDenied(posix(ENOENT)))
        #expect(VaultDriveFolder.isPermissionDenied(cocoa(NSFileWriteNoPermissionError, posix(EACCES))))
        #expect(!VaultDriveFolder.isPermissionDenied(cocoa(NSFileWriteNoPermissionError, posix(EPERM))))
        #expect(VaultDriveFolder.isPermissionDenied(cocoa(NSFileWriteNoPermissionError)))
        #expect(VaultDriveFolder.isPermissionDenied(cocoa(NSFileWriteVolumeReadOnlyError)))
        #expect(!VaultDriveFolder.isPermissionDenied(cocoa(NSFileWriteUnknownError, posix(ENOENT))))
        #expect(!VaultDriveFolder.isPermissionDenied(cocoa(NSFileNoSuchFileError)))
    }
}
