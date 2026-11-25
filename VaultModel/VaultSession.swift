import Darwin
import Foundation

// The size of the session's disk image: dynamic (ASIF), so its virtual size costs nothing until it
// is written. Room for the content to grow, but never closer to a full startup disk than the reserve.
nonisolated enum VaultSessionSizing {
    static let gibibyte = 1 << 30
    static let hostReserve = 20 * gibibyte
    // What APFS adds to the extracted content beyond the archive.
    static let extractionMargin = 512 << 20
    static let stagingMargin = 256 << 20

    // Whole GiB for `diskutil image create --size`; nil when the Mac lacks the room.
    static func imageSize(containerSize: Int, archiveSize: Int, hostFree: Int) -> Int? {
        let wanted = max(2 * containerSize, containerSize + 8 * gibibyte)
        let cap = max(hostFree - hostReserve, 0)
        let gibibytes = min((wanted + gibibyte - 1) / gibibyte, cap / gibibyte)
        guard gibibytes >= 1, gibibytes * gibibyte >= archiveSize + extractionMargin else { return nil }
        return gibibytes
    }

    static func canStage(fileSize: Int, free: Int) -> Bool {
        free - fileSize >= stagingMargin
    }
}

// What diskutil prints with -plist. The keys are its own and never localized; its messages are, so
// nothing reads one.
nonisolated enum VaultSessionPlist {
    static func dictionary(_ plist: Data) -> [String: Any]? {
        try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
    }

    struct Attachment: Equatable, Sendable {
        var devices: Set<String>
        var volumeDevice: String
        var mountPoint: String?
    }

    // `diskutil image attach --plist`: the image's devices and its one APFS volume, of that name when
    // one is given. An image attached again goes without: its volume may have been renamed in Finder
    // since, and the caller checks it by the recorded UUID.
    static func attachment(_ plist: Data, volumeName: String?) -> Attachment? {
        guard let entities = dictionary(plist)?["system-entities"] as? [[String: Any]] else { return nil }
        let devices = entities.compactMap { ($0["dev-entry"] as? String).map(bareName) }
        guard devices.count == entities.count, devices.allSatisfy(VaultSessionGuard.isDeviceName) else { return nil }
        let volumes = entities.filter { $0["content-hint"] as? String == "Apple_APFS_Volume" }
        guard volumes.count == 1, volumeName == nil || volumes[0]["volume-name"] as? String == volumeName,
              let device = (volumes[0]["dev-entry"] as? String).map(bareName), VaultSessionGuard.isSliceName(device)
        else { return nil }
        return Attachment(devices: Set(devices), volumeDevice: device, mountPoint: volumes[0]["mount-point"] as? String)
    }

    struct VolumeInfo: Equatable, Sendable {
        var device: String
        var uuid: String
        var diskImage: Bool
        var apfs: Bool
        // nil while unmounted.
        var mountPoint: String?
        var writable: Bool
    }

    enum VolumeAnswer: Equatable, Sendable {
        case found(VolumeInfo)
        // diskutil answered that it has no such volume.
        case notFound
        // No plist, or one that says nothing either way.
        case unreadable
    }

    // `diskutil info -plist <volume UUID or device>`.
    static func volume(_ plist: Data) -> VolumeAnswer {
        guard let info = dictionary(plist) else { return .unreadable }
        if info["Error"] as? Bool == true { return .notFound }
        guard let device = info["DeviceIdentifier"] as? String, let uuid = info["VolumeUUID"] as? String else { return .unreadable }
        let mounted = (info["MountPoint"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return .found(VolumeInfo(
            device: device, uuid: uuid, diskImage: info["BusProtocol"] as? String == "Disk Image",
            apfs: info["FilesystemType"] as? String == "apfs", mountPoint: mounted,
            writable: info["WritableVolume"] as? Bool ?? false
        ))
    }

    private static func bareName(_ entry: String) -> String {
        entry.hasPrefix("/dev/") ? String(entry.dropFirst(5)) : entry
    }
}

// An AppleDiskImageDevice in the IORegistry: the file behind an attached image, who attached it and
// the BSD names of every device below it (the image's disk, its partition, the APFS container and
// its volume).
nonisolated struct VaultImageDevice: Codable, Equatable, Sendable {
    var imagePath: String?
    var ownerUID: Int?
    var bsdNames: [String]
}

nonisolated enum VaultSessionImage: Equatable, Sendable {
    case detached
    case attached(devices: Set<String>)
    // Listed more than once, or attached by another user: never touched.
    case foreign(String)

    // `file` and each image's path compared as the caller resolved them.
    static func find(_ images: [VaultImageDevice], file: String, user: uid_t) -> VaultSessionImage {
        let ours = images.filter { $0.imagePath == file }
        guard let image = ours.first else { return .detached }
        guard ours.count == 1 else { return .foreign(String(localized: "the session's image is attached \(ours.count) times")) }
        guard image.ownerUID == Int(user) else { return .foreign(String(localized: "the session's image was attached by another user")) }
        return .attached(devices: Set(image.bsdNames))
    }
}

nonisolated struct VaultSessionVolume: Codable, Equatable, Sendable {
    var uuid: String
    var device: String
}

nonisolated struct VaultDiskRefusal: Error, Equatable, Sendable {
    var reason: String
}

// Only VaultSessionGuard makes one, from facts read right before the command runs.
nonisolated struct VerifiedDiskCommand: Equatable, Sendable {
    let arguments: [String]
    // The passphrase goes to the tool's standard input.
    let takesPassphrase: Bool

    fileprivate init(_ arguments: [String], takesPassphrase: Bool = false) {
        self.arguments = arguments
        self.takesPassphrase = takesPassphrase
    }
}

// An unmount without force goes to the kernel itself (unmount(2)) first, so DiskArbitration asks no
// other app unless the kernel finds the volume busy. macOS has no unmount by fsid for a user
// (MNT_BYFSID does not exist, the VFS_CTL_UMOUNT sysctl needs root) and funmount(2) of a descriptor
// is refused while that very descriptor holds the root, so it is addressed by the path a descriptor
// opened there just proved to be the root of the session's volume, and the descriptor is closed
// right before the call.
nonisolated struct VerifiedUnmount: Equatable, Sendable {
    let path: String

    fileprivate init(path: String) {
        self.path = path
    }
}

// The name of the vault's disk and of its link in the home folder, in the app's language: "Trezor"
// in Czech, "Vault" otherwise. A taken link name is numbered as Finder numbers a copy of a folder.
nonisolated enum VaultDiskName {
    static var current: String {
        String(localized: "Vault", comment: "The name of the vault's disk and of its link in the home folder.")
    }

    // What `current` is in each of the app's languages; a link an earlier run made in the other may
    // still be there.
    static let bases = ["Vault", "Trezor"]
    static let linkAttempts = 100

    static func numbered(_ base: String, attempt: Int) -> String {
        attempt == 0 ? base : "\(base) \(attempt + 1)"
    }

    // Every name a link of the app's may bear, in either language; a name a record holds counts only
    // if it is one of them, so no "/" ever reaches a path.
    static var linkNames: Set<String> {
        Set(Set(bases + [current]).flatMap { base in (0 ..< linkAttempts).map { numbered(base, attempt: $0) } })
    }

    static func isLinkName(_ name: String) -> Bool {
        !name.contains("/") && linkNames.contains(name)
    }
}

// A disk-changing command runs only for the session's own image: created only where nothing is,
// attached only while it is not, and every unmount, mount and eject addressed by the volume UUID
// recorded at the attach, which diskutil resolves to a disk image's volume whose device sits under
// the one AppleDiskImageDevice of the session file, attached by this user.
nonisolated enum VaultSessionGuard {
    static func create(file: String, folderPrivate: Bool, fileExists: Bool, gibibytes: Int, volumeName: String) throws(VaultDiskRefusal) -> VerifiedDiskCommand {
        try check(folderPrivate, "the session folder is not private")
        try check(!fileExists, "something is already where the session's image would go")
        try check(file.hasSuffix(".asif") && gibibytes >= 1, "not a session image")
        try check(isVolumeName(volumeName), "not a name for the session's volume")
        return VerifiedDiskCommand(
            [
                "image", "--stdinpassphrase", "create", "--encrypt", "blank", "--format", "ASIF", "--size", "\(gibibytes)Gi",
                "--volumeName", volumeName, "-fs", "APFS", file,
            ],
            takesPassphrase: true
        )
    }

    // A name diskutil takes as the name and never as an option or a path.
    static func isVolumeName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && !name.hasPrefix("-") && !name.contains("/") && !name.contains(":")
            && name.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    // Read-only, the image is attached without a mount, to be mounted read-only at the mount point by
    // `mount`: an attach with the read-only mount option makes the device read-only too, and a
    // volume that could not be saved has to be mounted writable again.
    static func attach(
        file: String, fileIsOurs: Bool, image: VaultSessionImage, mountPoint: String, mountPointReady: Bool, readOnly: Bool
    ) throws(VaultDiskRefusal) -> VerifiedDiskCommand {
        try check(fileIsOurs, "the session's image is not a file of yours in the session folder")
        try check(image == .detached, "the session's image is attached already")
        try check(mountPointReady, "the session's mount point is not ready")
        return VerifiedDiskCommand(
            ["image", "--stdinpassphrase", "--plist", "attach"] + (readOnly ? ["--noMount"] : ["--mountPoint", mountPoint]) + [file],
            takesPassphrase: true
        )
    }

    // The facts of one volume: `info` is `diskutil info -plist <uuid>`, `image` what the IORegistry
    // says of the session file.
    static func verify(_ volume: VaultSessionVolume, info: Data, image: VaultSessionImage) throws(VaultDiskRefusal) -> VaultSessionPlist.VolumeInfo {
        try check(isUUID(volume.uuid), "the recorded volume UUID is malformed")
        guard case .found(let found) = VaultSessionPlist.volume(info) else { throw VaultDiskRefusal(reason: String(localized: "diskutil does not describe the volume")) }
        try check(sameUUID(found.uuid, volume.uuid), "the volume has another UUID")
        try check(isSliceName(found.device), "the volume's device is malformed")
        try check(found.diskImage, "the volume is not on a disk image")
        try check(found.apfs, "the volume is not APFS")
        switch image {
        case .attached(let devices):
            try check(devices.contains(found.device), "the volume is not on the session's image")
        case .detached:
            throw VaultDiskRefusal(reason: String(localized: "the session's image is not attached"))
        case .foreign(let reason):
            throw VaultDiskRefusal(reason: reason)
        }
        return found
    }

    static func forcedUnmount(_ volume: VaultSessionVolume, info: Data, image: VaultSessionImage) throws(VaultDiskRefusal) -> VerifiedDiskCommand {
        _ = try verify(volume, info: info, image: image)
        return VerifiedDiskCommand(["unmount", "force", volume.uuid])
    }

    // Only once a VerifiedUnmount was refused as busy (VaultKernelUnmount).
    static func politeUnmount(_ volume: VaultSessionVolume, info: Data, image: VaultSessionImage) throws(VaultDiskRefusal) -> VerifiedDiskCommand {
        _ = try verify(volume, info: info, image: image)
        return VerifiedDiskCommand(["unmount", volume.uuid])
    }

    // `path` is where the caller opened a descriptor right before, and `mounted` what that descriptor
    // found. Both have to be where diskutil says the volume is mounted, compared as `resolve`
    // canonicalizes a path, and the descriptor the root of the session's volume there: no unmount is
    // made for any other path.
    static func unmount(
        _ volume: VaultSessionVolume, at path: String, mounted: VaultMountedFileSystem, info: Data, image: VaultSessionImage,
        resolve: (String) -> String
    ) throws(VaultDiskRefusal) -> VerifiedUnmount {
        let found = try verify(volume, info: info, image: image)
        guard let place = found.mountPoint else { throw VaultDiskRefusal(reason: String(localized: "the volume is not mounted")) }
        let target = resolve(place)
        try check(target.hasPrefix("/") && !target.hasSuffix("/"), "the mount point is malformed")
        try check(resolve(path) == target, "the volume is not mounted there")
        try check(
            isSessionMount(mounted, of: VaultSessionVolume(uuid: volume.uuid, device: found.device), at: target),
            "the folder is not the root of the session's volume"
        )
        return VerifiedUnmount(path: target)
    }

    // A read-only mount is always hidden (nobrowse), a writable one only when asked, so that Finder
    // neither lists nor ejects it.
    static func mount(
        _ volume: VaultSessionVolume, at path: String, readOnly: Bool, hidden: Bool, mountPointReady: Bool, info: Data,
        image: VaultSessionImage
    ) throws(VaultDiskRefusal) -> VerifiedDiskCommand {
        let found = try verify(volume, info: info, image: image)
        try check(found.mountPoint == nil, "the volume is mounted already")
        try check(mountPointReady, "the session's mount point is not ready")
        return VerifiedDiskCommand(
            ["mount"] + (readOnly ? ["readOnly"] : []) + (readOnly || hidden ? ["nobrowse"] : []) + ["-mountPoint", path, volume.uuid]
        )
    }

    // An eject by the volume detaches the whole image.
    static func eject(_ volume: VaultSessionVolume, force: Bool, info: Data, image: VaultSessionImage) throws(VaultDiskRefusal) -> VerifiedDiskCommand {
        _ = try verify(volume, info: info, image: image)
        return VerifiedDiskCommand(["eject"] + (force ? ["force"] : []) + [volume.uuid])
    }

    // fstatfs, the volume UUID and the path of a descriptor opened at the mount point: the session's
    // volume, mounted there, and the descriptor its root, not the folder beneath.
    static func isSessionMount(_ found: VaultMountedFileSystem, of volume: VaultSessionVolume, at path: String) -> Bool {
        found.device == "/dev/\(volume.device)" && found.type == "apfs" && sameUUID(found.volumeUUID, volume.uuid)
            && found.path == found.mountPoint && found.path == path
    }

    static func isUUID(_ text: String) -> Bool {
        text.count == 36 && UUID(uuidString: text) != nil
    }

    static func sameUUID(_ found: String?, _ expected: String) -> Bool {
        guard let found, let a = UUID(uuidString: found), let b = UUID(uuidString: expected) else { return false }
        return a == b
    }

    static func isDeviceName(_ name: String) -> Bool {
        isWholeDiskName(name) || isSliceName(name)
    }

    static func isWholeDiskName(_ name: String) -> Bool {
        guard name.hasPrefix("disk") else { return false }
        let number = name.dropFirst(4)
        return !number.isEmpty && number.allSatisfy { $0.isASCII && $0.isNumber }
    }

    // A volume or disk to ask `diskutil info` about.
    static func isQueryTarget(_ text: String) -> Bool {
        isUUID(text) || isDeviceName(text)
    }

    static func isSliceName(_ name: String) -> Bool {
        guard name.hasPrefix("disk") else { return false }
        let parts = name.dropFirst(4).split(separator: "s", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    private static func check(_ condition: Bool, _ reason: @autoclosure () -> String.LocalizationValue) throws(VaultDiskRefusal) {
        if !condition { throw VaultDiskRefusal(reason: String(localized: reason())) }
    }
}

nonisolated enum VaultSessionFolder {
    // The folder that holds the session's image and mount point keeps every other account out: the
    // volume has ownership off, so its own permissions protect nothing.
    static func isPrivate(mode: mode_t, owner: uid_t, user: uid_t, hasACL: Bool) -> Bool {
        mode & S_IFMT == S_IFDIR && owner == user && mode & 0o7777 == 0o700 && !hasACL
    }
}

// Kept beside the session's image from the attach to the lock, so that a start after a crash knows
// what the image is: no key, no digest, nothing from inside the vault.
nonisolated struct VaultSessionRecord: Codable, Equatable, Sendable {
    var vaultID: Data
    var volume: VaultSessionVolume
    // The vault file as the unlock found it; nil while unknown, which makes a lock write a conflict
    // copy rather than over the file.
    var mark: VaultFileMark?
    // The whole vault is on the volume; until then it holds nothing worth saving.
    var finished: Bool
    // A lock saved the content, or found it unchanged, and the volume is read-only since.
    var saved = false
    // The name of the home folder's link to the volume, written before the link is made; absent in a
    // record that names none.
    var link: String?
}

nonisolated enum SessionState: Equatable, Sendable {
    case mounted(path: String, writable: Bool)
    case unmounted
    case detached
    // A tool gave no answer, or the facts contradict the session: nothing is touched.
    case unknown(String)
}

// A lock's own unmount without force that failed, or whose check did, as an eject someone else made
// at the same moment took the volume away under it: that eject's lock, not a failure. Unmounted by
// now, the lock goes on to its read-only mount; detached, or half gone while an eject is known to be
// under way, it starts over; still mounted or not known, the failure stands.
nonisolated enum VaultUnmountRace: Equatable, Sendable {
    case goOn
    case startOver
    case fail

    static func decide(_ state: SessionState, ejecting: Bool, mayRestart: Bool) -> VaultUnmountRace {
        switch state {
        case .unmounted: .goOn
        case .detached: mayRestart ? .startOver : .fail
        case .unknown: ejecting && mayRestart ? .startOver : .fail
        case .mounted: .fail
        }
    }
}

// The app's own unmount without force. The kernel's EBUSY may come from a root service alone, which
// libproc cannot show and which DiskArbitration asks to let go: revisiond keeps the versions database
// .DocumentRevisions-V100 open once an app like Preview opened a file there. So a busy volume is
// asked for once through diskutil, as Finder's eject asks, and that unmount's outcome is read from
// the volume's state afterwards (VaultDiskutilUnmount), never from diskutil's words.
nonisolated enum VaultKernelUnmount: Equatable, Sendable {
    case unmounted
    case askDiskArbitration
    case failed(Int32)

    static func decide(_ code: Int32) -> VaultKernelUnmount {
        switch code {
        case 0: .unmounted
        case EBUSY: .askDiskArbitration
        default: .failed(code)
        }
    }
}

// An unmount through diskutil, with or without force, by the volume's state after it.
nonisolated enum VaultDiskutilUnmount: Equatable, Sendable {
    case unmounted
    case busy(path: String)
    case stopped
    case unknown(String)

    static func decide(_ state: SessionState, stopped: Bool) -> VaultDiskutilUnmount {
        switch state {
        case .unmounted, .detached: .unmounted
        case .mounted(let path, _): stopped ? .stopped : .busy(path: path)
        case .unknown(let reason): stopped ? .stopped : .unknown(reason)
        }
    }
}

// Spotlight on the session's volume, as `mdutil -s` tells it. mdutil exits 0 with its own errors as
// well ("Error: unknown indexing state."), so its status tells only a run that did not end well, and
// an answer that does not say indexing is on counts as off: the marker is what holds then.
nonisolated enum SpotlightCheck: Equatable, Sendable {
    case off
    case indexing
    // mdutil was stopped or did not end well: its state is not known.
    case unchecked(String)

    static func read(exit: Int32, stopped: Bool, output: String, summary: String) -> SpotlightCheck {
        guard !stopped, exit == 0 else { return .unchecked(summary) }
        return output.localizedCaseInsensitiveContains("Indexing enabled") ? .indexing : .off
    }
}

// What the first holder of a busy volume is called: the executable's name of the first process
// that is not this one; nil when none is.
nonisolated enum VaultHolder {
    // An app's own display name ("Náhled" on a Czech Mac), else its program's file name.
    static func name(of pids: [Int32], own: Int32, appName: (Int32) -> String?, path: (Int32) -> String?) -> String? {
        for pid in pids where pid != own && pid > 0 {
            if let name = appName(pid), !name.isEmpty { return name }
            if let found = path(pid), case let name = URL(filePath: found).lastPathComponent, !name.isEmpty, name != "/" { return name }
        }
        return nil
    }
}

// Before a session's volume is mounted writable its record says unsaved, and a record that cannot be
// written keeps it from being mounted so: a crash in between would leave a writable volume behind a
// record that the next start removes without asking.
nonisolated enum VaultWritableMount {
    static func run(_ record: VaultSessionRecord, save: (VaultSessionRecord) -> Bool, mount: () async -> Bool) async -> Bool {
        var unsaved = record
        unsaved.saved = false
        guard save(unsaved) else { return false }
        return await mount()
    }
}

// What a start finds of an earlier run's session.
nonisolated enum VaultLeftSession: Equatable, Sendable {
    case none
    // Attached with a finished unlock: its content can be saved or discarded.
    case attached(VaultSessionRecord)
    // Attached and saved: nothing is lost by removing it while its volume is still read-only.
    case saved(VaultSessionRecord)
    // Attached without a readable record: offered like `attached`, as it may hold unsaved content.
    case orphan
    // Attached, but the unlock never finished: nothing on it to save.
    case unfinished(VaultSessionRecord)
    // The image outlived its attachment (a restart): the key is gone, and so is what was not saved.
    case lost
    // Files of a session that ended, was saved or never held anything.
    case stale
    case foreign(String)

    static func decide(fileExists: Bool, record: VaultSessionRecord?, image: VaultSessionImage) -> VaultLeftSession {
        switch image {
        case .foreign(let reason):
            return .foreign(reason)
        case .attached:
            guard let record else { return .orphan }
            guard record.finished else { return .unfinished(record) }
            return record.saved ? .saved(record) : .attached(record)
        case .detached:
            guard fileExists || record != nil else { return .none }
            guard fileExists, let record, record.finished, !record.saved else { return .stale }
            return .lost
        }
    }
}

// What decides whether a lock writes: every file's path, size and modification time to the
// nanosecond, and every folder's path. Folder times are left out, as Finder bumps them by leaving a
// .DS_Store after merely showing a folder; the junk the archive leaves out is left out too. Paths
// count in NFC, as the archive stores them.
nonisolated struct VaultSnapshot: Equatable, Sendable {
    private struct Record: Equatable, Sendable {
        var path: [UInt8]
        var isDirectory: Bool
        var size: Int
        var mtime: Int
        var nanoseconds: Int
    }

    private let records: [Record]

    init(_ scan: VaultScan) {
        records = zip(scan.entries, scan.nanoseconds).map { entry, nanoseconds in
            Record(
                path: Array(entry.path.precomposedStringWithCanonicalMapping.utf8), isDirectory: entry.isDirectory,
                size: entry.isDirectory ? 0 : entry.size, mtime: entry.isDirectory ? 0 : entry.mtime,
                nanoseconds: entry.isDirectory ? 0 : nanoseconds
            )
        }
        .sorted { $0.path.lexicographicallyPrecedes($1.path) }
    }

    var count: Int { records.count }
}

// Where a lock's sealed content goes: over the vault file only while it is still the one unlocked
// (checked again under the coordinated write), beside it otherwise, and into the Unsaved folder when
// it is gone.
nonisolated enum VaultLockTarget: Equatable, Sendable {
    case replace(URL, expected: VaultFileMark)
    case conflict(URL)
    case aside

    static func decide(file: URL?, unlockMark: VaultFileMark?) -> VaultLockTarget {
        guard let file else { return .aside }
        guard let unlockMark else { return .conflict(file) }
        return .replace(file, expected: unlockMark)
    }
}

// The staged file before it replaces anything: a header that parses and is the one sealed, and the
// length the archive gives.
nonisolated enum VaultStagedCheck {
    static func isValid(head: Data, size: Int, sealed header: VaultHeader, archiveSize: Int) -> Bool {
        guard size == VaultContainer.fileSize(archiveSize: archiveSize), head == header.bytes else { return false }
        return (try? VaultHeader.parse(head, fileSize: size)) == header
    }
}

// The archive of a container streamed onto the session's volume in one pass, each segment
// authenticated before its content is written, and the snapshot of what landed there. A failure
// leaves whatever was written to the caller, which discards the whole volume.
nonisolated enum VaultSessionFill {
    static func fill(_ input: some VaultRandomInput, header: VaultHeader, key: VaultKey, into root: VaultDirectory) throws -> VaultSnapshot {
        try VaultContainer.unpack(input, header: header, key: key, into: VaultExtraction(into: root))
        return VaultSnapshot(try VaultArchive.scan(root))
    }

    // `discard` runs on every failure after `create`, before the error goes on.
    static func run<Volume>(
        create: () async throws -> Volume, fill: (Volume) async throws -> VaultSnapshot, discard: (Volume) async -> Void
    ) async throws -> (Volume, VaultSnapshot) {
        let volume = try await create()
        do {
            return (volume, try await fill(volume))
        } catch {
            await discard(volume)
            throw error
        }
    }
}
