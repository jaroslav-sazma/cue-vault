import Darwin
import Foundation
import Testing

// Captured on macOS 27 (fixtures/session/) by the end-to-end probe from a throwaway 1 GiB session
// image: what `diskutil image attach --plist` printed, `diskutil info -plist` of its volume mounted
// writable, read-only, unmounted and after the eject, and what the IORegistry listed for the image.
// Paths are placeholders.
private func fixture(_ name: String) throws -> Data {
    try Data(contentsOf: Vectors.repoRoot.appending(path: "fixtures/session/\(name)"))
}

private func edited(_ name: String, _ edit: (inout [String: Any]) -> Void) throws -> Data {
    var dictionary = try #require(VaultSessionPlist.dictionary(try fixture(name)))
    edit(&dictionary)
    return try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
}

private let user: uid_t = 501
private let volumeUUID = "CA0C9826-6D62-4E8E-B37D-864B91BECBC9"
private let volume = VaultSessionVolume(uuid: volumeUUID, device: "disk9s1")
private let sessionFile = "/Users/user/Library/Application Support/Cue Vault/Session/session.asif"
private let mountPath = "/Users/user/Library/Application Support/Cue Vault/Session/Mount"
private let gib = VaultSessionSizing.gibibyte
private let rootMount = VaultMountedFileSystem(device: "/dev/disk9s1", mountPoint: mountPath, type: "apfs", volumeUUID: volumeUUID, path: mountPath)
private let same: (String) -> String = { $0 }

private func imageDevice() throws -> VaultImageDevice {
    try PropertyListDecoder().decode(VaultImageDevice.self, from: try fixture("image-device.plist"))
}

private func attachedImage() throws -> VaultSessionImage {
    VaultSessionImage.find([try imageDevice()], file: sessionFile, user: user)
}

@Suite("Session image size")
struct VaultSessionSizingTests {
    @Test("twice the vault or 8 GiB more, whichever is larger, in whole GiB")
    func wanted() {
        #expect(VaultSessionSizing.imageSize(containerSize: 1_000, archiveSize: 900, hostFree: 500 * gib) == 9)
        #expect(VaultSessionSizing.imageSize(containerSize: 8 * gib, archiveSize: 8 * gib - 100, hostFree: 500 * gib) == 16)
        #expect(VaultSessionSizing.imageSize(containerSize: 20 * gib + 1, archiveSize: 20 * gib, hostFree: 500 * gib) == 41)
    }

    @Test("never closer than 20 GiB to a full startup disk")
    func capped() {
        #expect(VaultSessionSizing.imageSize(containerSize: 10 * gib, archiveSize: 10 * gib - 100, hostFree: 32 * gib) == 12)
        #expect(VaultSessionSizing.imageSize(containerSize: 100 << 20, archiveSize: 99 << 20, hostFree: 21 * gib + 5) == 1)
    }

    @Test("refused when the cap leaves no room for the archive and its margin")
    func refused() {
        #expect(VaultSessionSizing.imageSize(containerSize: 1_000, archiveSize: 900, hostFree: 20 * gib) == nil)
        #expect(VaultSessionSizing.imageSize(containerSize: 1_000, archiveSize: 900, hostFree: 0) == nil)
        #expect(VaultSessionSizing.imageSize(containerSize: gib, archiveSize: gib - 100, hostFree: 21 * gib) == nil)
        #expect(VaultSessionSizing.imageSize(containerSize: 10 * gib, archiveSize: 10 * gib - 100, hostFree: 30 * gib) == nil)
        #expect(VaultSessionSizing.imageSize(containerSize: 10 * gib, archiveSize: 10 * gib - 100, hostFree: 31 * gib) == 11)
        #expect(VaultSessionSizing.imageSize(containerSize: 10 * gib, archiveSize: 10 * gib - 100, hostFree: 31 * gib - 1) == nil)
    }

    @Test("a staged file needs its length and a margin free")
    func staging() {
        #expect(VaultSessionSizing.canStage(fileSize: gib, free: gib + VaultSessionSizing.stagingMargin))
        #expect(!VaultSessionSizing.canStage(fileSize: gib, free: gib + VaultSessionSizing.stagingMargin - 1))
    }
}

@Suite("Session image plists")
struct VaultSessionPlistTests {
    @Test("the attach names the image's four devices and its one volume Vault at the mount point")
    func attach() throws {
        let found = try #require(VaultSessionPlist.attachment(try fixture("attach.plist"), volumeName: "Vault"))
        #expect(found.devices == ["disk8", "disk8s1", "disk9", "disk9s1"])
        #expect(found.volumeDevice == "disk9s1")
        #expect(found.mountPoint == mountPath)
        #expect(VaultSessionPlist.attachment(try fixture("attach.plist"), volumeName: "Other") == nil)
    }

    @Test("an image attached again is found by its one volume whatever its name, as Finder may have renamed it")
    func attachRenamed() throws {
        let renamed = try edited("attach.plist") { plist in
            var entities = plist["system-entities"] as! [[String: Any]]
            entities[3]["volume-name"] = "Keys"
            plist["system-entities"] = entities
        }
        #expect(VaultSessionPlist.attachment(renamed, volumeName: "Vault") == nil)
        #expect(VaultSessionPlist.attachment(renamed, volumeName: nil)?.volumeDevice == "disk9s1")
    }

    @Test("an attach with another number of volumes or a malformed device is refused")
    func attachRefused() throws {
        let twice = try edited("attach.plist") { plist in
            var entities = plist["system-entities"] as! [[String: Any]]
            var copy = entities[3]
            copy["dev-entry"] = "disk9s2"
            entities.append(copy)
            plist["system-entities"] = entities
        }
        let none = try edited("attach.plist") { plist in
            plist["system-entities"] = Array((plist["system-entities"] as! [[String: Any]]).prefix(3))
        }
        let malformed = try edited("attach.plist") { plist in
            var entities = plist["system-entities"] as! [[String: Any]]
            entities[2]["dev-entry"] = "../disk9"
            plist["system-entities"] = entities
        }
        for plist in [twice, none, malformed, Data("not a plist".utf8)] {
            #expect(VaultSessionPlist.attachment(plist, volumeName: "Vault") == nil)
            #expect(VaultSessionPlist.attachment(plist, volumeName: nil) == nil)
        }
    }

    @Test("the volume's info says where it is mounted and whether it is writable")
    func volumeStates() throws {
        guard case .found(let writable) = VaultSessionPlist.volume(try fixture("volume-info-writable.plist")),
              case .found(let readOnly) = VaultSessionPlist.volume(try fixture("volume-info-read-only.plist")),
              case .found(let unmounted) = VaultSessionPlist.volume(try fixture("volume-info-unmounted.plist"))
        else {
            Issue.record("a volume's info did not parse")
            return
        }
        for info in [writable, readOnly, unmounted] {
            #expect(info.uuid == volumeUUID && info.device == "disk9s1" && info.diskImage && info.apfs)
        }
        #expect(writable.mountPoint == mountPath && writable.writable)
        #expect(readOnly.mountPoint == mountPath && !readOnly.writable)
        #expect(unmounted.mountPoint == nil)
        #expect(VaultSessionPlist.volume(try fixture("volume-info-gone.plist")) == .notFound)
        #expect(VaultSessionPlist.volume(Data()) == .unreadable)
        let noUUID = try edited("volume-info-writable.plist") { $0["VolumeUUID"] = nil }
        #expect(VaultSessionPlist.volume(noUUID) == .unreadable)
    }

    @Test("a busy volume names the first program holding it that is not the app")
    func holder() {
        let paths: [Int32: String] = [10: "/Applications/TextEdit.app/Contents/MacOS/TextEdit", 11: "/bin/sleep", 12: "/", 13: "/System/Applications/Preview.app/Contents/MacOS/Preview"]
        let apps: [Int32: String] = [13: "Náhled"]
        func name(_ pids: [Int32], own: Int32) -> String? { VaultHolder.name(of: pids, own: own, appName: { apps[$0] }) { paths[$0] } }
        #expect(name([10, 11], own: 10) == "sleep")
        #expect(name([11, 10], own: 1) == "sleep")
        #expect(name([99, 10], own: 1) == "TextEdit", "one whose path cannot be read is passed over")
        #expect(name([13], own: 1) == "Náhled", "an app goes by its display name")
        #expect(name([12, 0, -1], own: 1) == nil)
        #expect(name([10], own: 10) == nil, "the app itself is never named")
        #expect(name([], own: 10) == nil)
    }
}

@Suite("Session image identity")
struct VaultSessionIdentityTests {
    @Test("the session file's one image, attached by this user, with its devices")
    func find() throws {
        let ours = try imageDevice()
        #expect(try attachedImage() == .attached(devices: ["disk8", "disk8s1", "disk9", "disk9s1"]))
        let other = VaultImageDevice(imagePath: "/System/Library/AssetsV2/x.dmg", ownerUID: 0, bsdNames: ["disk4", "disk4s1"])
        #expect(VaultSessionImage.find([other, ours], file: sessionFile, user: user) == .attached(devices: Set(ours.bsdNames)))
        #expect(VaultSessionImage.find([other], file: sessionFile, user: user) == .detached)
        #expect(VaultSessionImage.find([], file: sessionFile, user: user) == .detached)
        var foreign = ours
        foreign.ownerUID = 502
        guard case .foreign = VaultSessionImage.find([foreign], file: sessionFile, user: user) else {
            Issue.record("an image of another user passed")
            return
        }
        guard case .foreign = VaultSessionImage.find([ours, ours], file: sessionFile, user: user) else {
            Issue.record("an image listed twice passed")
            return
        }
        var unowned = ours
        unowned.ownerUID = nil
        #expect(VaultSessionImage.find([unowned], file: sessionFile, user: user) != .attached(devices: Set(ours.bsdNames)))
    }

    @Test("every step passes for the session's own volume, with the exact command")
    func commands() throws {
        let image = try attachedImage()
        let writable = try fixture("volume-info-writable.plist")
        let unmounted = try fixture("volume-info-unmounted.plist")
        #expect(try VaultSessionGuard.verify(volume, info: writable, image: image).device == "disk9s1")
        #expect(try VaultSessionGuard.forcedUnmount(volume, info: writable, image: image).arguments == ["unmount", "force", volumeUUID])
        #expect(try VaultSessionGuard.politeUnmount(volume, info: writable, image: image).arguments == ["unmount", volumeUUID])
        #expect(try VaultSessionGuard.unmount(volume, at: mountPath, mounted: rootMount, info: writable, image: image, resolve: same).path == mountPath)
        #expect(try VaultSessionGuard.eject(volume, force: false, info: writable, image: image).arguments == ["eject", volumeUUID])
        #expect(try VaultSessionGuard.eject(volume, force: true, info: writable, image: image).arguments == ["eject", "force", volumeUUID])
        let readOnly = try VaultSessionGuard.mount(
            volume, at: mountPath, readOnly: true, hidden: false, mountPointReady: true, info: unmounted, image: image
        )
        #expect(readOnly.arguments == ["mount", "readOnly", "nobrowse", "-mountPoint", mountPath, volumeUUID])
        #expect(!readOnly.takesPassphrase)
        let rw = try VaultSessionGuard.mount(volume, at: mountPath, readOnly: false, hidden: false, mountPointReady: true, info: unmounted, image: image)
        #expect(rw.arguments == ["mount", "-mountPoint", mountPath, volumeUUID])
        let hidden = try VaultSessionGuard.mount(volume, at: mountPath, readOnly: false, hidden: true, mountPointReady: true, info: unmounted, image: image)
        #expect(hidden.arguments == ["mount", "nobrowse", "-mountPoint", mountPath, volumeUUID])
    }

    @Test("a check that fails runs nothing", arguments: [
        "another UUID", "not a disk image", "not APFS", "a malformed device", "a device of another image", "detached", "foreign",
        "a malformed recorded UUID", "gone", "no plist",
    ])
    func refusals(_ variant: String) throws {
        var recorded = volume
        var image = try attachedImage()
        var info = try fixture("volume-info-writable.plist")
        switch variant {
        case "another UUID": info = try edited("volume-info-writable.plist") { $0["VolumeUUID"] = "00000000-0000-4000-8000-000000000000" }
        case "not a disk image": info = try edited("volume-info-writable.plist") { $0["BusProtocol"] = "Apple Fabric" }
        case "not APFS": info = try edited("volume-info-writable.plist") { $0["FilesystemType"] = "hfs" }
        case "a malformed device": info = try edited("volume-info-writable.plist") { $0["DeviceIdentifier"] = "disk9s1/../disk3s5" }
        case "a device of another image": info = try edited("volume-info-writable.plist") { $0["DeviceIdentifier"] = "disk3s5" }
        case "detached": image = .detached
        case "foreign": image = .foreign("attached by another user")
        case "a malformed recorded UUID": recorded.uuid = "disk9s1"
        case "gone": info = try fixture("volume-info-gone.plist")
        default: info = Data("diskutil: unknown error".utf8)
        }
        #expect(throws: VaultDiskRefusal.self) { try VaultSessionGuard.forcedUnmount(recorded, info: info, image: image) }
        #expect(throws: VaultDiskRefusal.self) { try VaultSessionGuard.politeUnmount(recorded, info: info, image: image) }
        #expect(throws: VaultDiskRefusal.self) { try VaultSessionGuard.unmount(recorded, at: mountPath, mounted: rootMount, info: info, image: image, resolve: same) }
        #expect(throws: VaultDiskRefusal.self) { try VaultSessionGuard.eject(recorded, force: true, info: info, image: image) }
        #expect(throws: VaultDiskRefusal.self) {
            try VaultSessionGuard.mount(recorded, at: mountPath, readOnly: true, hidden: false, mountPointReady: true, info: info, image: image)
        }
    }

    @Test("a mount goes only to an unmounted volume and a ready mount point")
    func mountRefusals() throws {
        let image = try attachedImage()
        #expect(throws: VaultDiskRefusal.self) {
            try VaultSessionGuard.mount(volume, at: mountPath, readOnly: true, hidden: false, mountPointReady: true, info: try fixture("volume-info-read-only.plist"), image: image)
        }
        #expect(throws: VaultDiskRefusal.self) {
            try VaultSessionGuard.mount(volume, at: mountPath, readOnly: true, hidden: false, mountPointReady: false, info: try fixture("volume-info-unmounted.plist"), image: image)
        }
    }

    @Test("an unmount without force goes only to the root of the session's volume, mounted where diskutil says")
    func directUnmountRefusals() throws {
        let image = try attachedImage()
        let writable = try fixture("volume-info-writable.plist")
        var beneath = rootMount
        beneath.device = "/dev/disk3s5"
        beneath.mountPoint = "/System/Volumes/Data"
        var inside = rootMount
        inside.path = mountPath + "/docs"
        var otherVolume = rootMount
        otherVolume.volumeUUID = "00000000-0000-4000-8000-000000000000"
        for mounted in [beneath, inside, otherVolume] {
            #expect(throws: VaultDiskRefusal.self) { try VaultSessionGuard.unmount(volume, at: mountPath, mounted: mounted, info: writable, image: image, resolve: same) }
        }
        #expect(throws: VaultDiskRefusal.self) {
            try VaultSessionGuard.unmount(volume, at: "/Volumes/Other", mounted: rootMount, info: writable, image: image, resolve: same)
        }
        for path in ["/", "", mountPath + "/"] {
            var there = rootMount
            there.path = path
            there.mountPoint = path
            #expect(throws: VaultDiskRefusal.self) { try VaultSessionGuard.unmount(volume, at: path, mounted: there, info: writable, image: image, resolve: same) }
        }
        #expect(throws: VaultDiskRefusal.self) {
            try VaultSessionGuard.unmount(
                volume, at: mountPath, mounted: rootMount, info: try fixture("volume-info-unmounted.plist"), image: image, resolve: same
            )
        }
        var elsewhere = rootMount
        elsewhere.mountPoint = "/Volumes/Vault"
        elsewhere.path = "/Volumes/Vault"
        let mountedElsewhere = try edited("volume-info-writable.plist") { $0["MountPoint"] = "/Volumes/Vault" }
        #expect(
            try VaultSessionGuard.unmount(volume, at: "/Volumes/Vault", mounted: elsewhere, info: mountedElsewhere, image: image, resolve: same)
                .path == "/Volumes/Vault"
        )
    }

    @Test("an unmount without force is made only for the path diskutil gives, compared canonicalized")
    func directUnmountPath() throws {
        let image = try attachedImage()
        let writable = try fixture("volume-info-writable.plist")
        var elsewhere = rootMount
        elsewhere.mountPoint = "/Volumes/Vault"
        elsewhere.path = "/Volumes/Vault"
        #expect(throws: VaultDiskRefusal.self, "diskutil says the volume is at the mount point, not there") {
            try VaultSessionGuard.unmount(volume, at: "/Volumes/Vault", mounted: elsewhere, info: writable, image: image, resolve: same)
        }
        let mountedElsewhere = try edited("volume-info-writable.plist") { $0["MountPoint"] = "/Volumes/Vault" }
        #expect(throws: VaultDiskRefusal.self, "the descriptor's facts are not of the path diskutil gives") {
            try VaultSessionGuard.unmount(volume, at: "/Volumes/Vault", mounted: rootMount, info: mountedElsewhere, image: image, resolve: same)
        }
        let resolved: (String) -> String = { $0 == "/private/link/Mount" ? mountPath : $0 }
        let viaLink = try edited("volume-info-writable.plist") { $0["MountPoint"] = "/private/link/Mount" }
        #expect(try VaultSessionGuard.unmount(volume, at: mountPath, mounted: rootMount, info: viaLink, image: image, resolve: resolved).path == mountPath)
        #expect(
            try VaultSessionGuard.unmount(volume, at: "/private/link/Mount", mounted: rootMount, info: writable, image: image, resolve: resolved)
                .path == mountPath,
            "the call addresses the canonical path"
        )
        let malformed = try edited("volume-info-writable.plist") { $0["MountPoint"] = "/" }
        var root = rootMount
        root.mountPoint = "/"
        root.path = "/"
        #expect(throws: VaultDiskRefusal.self) {
            try VaultSessionGuard.unmount(volume, at: "/", mounted: root, info: malformed, image: image, resolve: same)
        }
    }

    @Test("an image is created only where nothing is, in a private folder, and attached only while it is not")
    func createAndAttach() throws {
        let create = try VaultSessionGuard.create(file: sessionFile, folderPrivate: true, fileExists: false, gibibytes: 9, volumeName: "Trezor")
        #expect(create.arguments == [
            "image", "--stdinpassphrase", "create", "--encrypt", "blank", "--format", "ASIF", "--size", "9Gi", "--volumeName", "Trezor",
            "-fs", "APFS", sessionFile,
        ])
        #expect(create.takesPassphrase)
        #expect(throws: VaultDiskRefusal.self) { try VaultSessionGuard.create(file: sessionFile, folderPrivate: true, fileExists: true, gibibytes: 9, volumeName: "Vault") }
        #expect(throws: VaultDiskRefusal.self) { try VaultSessionGuard.create(file: sessionFile, folderPrivate: false, fileExists: false, gibibytes: 9, volumeName: "Vault") }
        #expect(throws: VaultDiskRefusal.self) { try VaultSessionGuard.create(file: sessionFile, folderPrivate: true, fileExists: false, gibibytes: 0, volumeName: "Vault") }
        for name in ["", "-fs", "a/b", "a:b", "line\nbreak", String(repeating: "x", count: 65)] {
            #expect(throws: VaultDiskRefusal.self, "\(name)") {
                try VaultSessionGuard.create(file: sessionFile, folderPrivate: true, fileExists: false, gibibytes: 9, volumeName: name)
            }
        }
        let attach = try VaultSessionGuard.attach(
            file: sessionFile, fileIsOurs: true, image: .detached, mountPoint: mountPath, mountPointReady: true, readOnly: false
        )
        #expect(attach.arguments == ["image", "--stdinpassphrase", "--plist", "attach", "--mountPoint", mountPath, sessionFile])
        #expect(attach.takesPassphrase)
        let again = try VaultSessionGuard.attach(
            file: sessionFile, fileIsOurs: true, image: .detached, mountPoint: mountPath, mountPointReady: true, readOnly: true
        )
        #expect(again.arguments == ["image", "--stdinpassphrase", "--plist", "attach", "--noMount", sessionFile])
        #expect(again.takesPassphrase)
        #expect(throws: VaultDiskRefusal.self) {
            try VaultSessionGuard.attach(file: sessionFile, fileIsOurs: true, image: try attachedImage(), mountPoint: mountPath, mountPointReady: true, readOnly: false)
        }
        #expect(throws: VaultDiskRefusal.self) {
            try VaultSessionGuard.attach(file: sessionFile, fileIsOurs: false, image: .detached, mountPoint: mountPath, mountPointReady: true, readOnly: false)
        }
        #expect(throws: VaultDiskRefusal.self) {
            try VaultSessionGuard.attach(file: sessionFile, fileIsOurs: true, image: .detached, mountPoint: mountPath, mountPointReady: false, readOnly: false)
        }
    }

    @Test("device names and UUIDs are told from anything else")
    func names() {
        for name in ["disk0", "disk9", "disk12"] { #expect(VaultSessionGuard.isWholeDiskName(name) && !VaultSessionGuard.isSliceName(name)) }
        for name in ["disk9s1", "disk12s10"] { #expect(VaultSessionGuard.isSliceName(name) && !VaultSessionGuard.isWholeDiskName(name)) }
        for name in ["disk", "disks1", "disk9s", "disk9s1s2", "/dev/disk9", "disk٩", "disk9 ", "Disk9", "disk-1"] {
            #expect(!VaultSessionGuard.isDeviceName(name), "\(name)")
        }
        #expect(VaultSessionGuard.isQueryTarget(volumeUUID) && VaultSessionGuard.isQueryTarget("disk9s1"))
        #expect(!VaultSessionGuard.isQueryTarget("-plist") && !VaultSessionGuard.isQueryTarget("/Users/user"))
        #expect(VaultSessionGuard.sameUUID(volumeUUID.lowercased(), volumeUUID))
    }

    @Test("the mount point counts only as the root of the session's volume mounted there")
    func sessionMount() {
        let found = rootMount
        #expect(VaultSessionGuard.isSessionMount(found, of: volume, at: mountPath))
        var beneath = found
        beneath.mountPoint = "/System/Volumes/Data"
        beneath.device = "/dev/disk3s5"
        var other = found
        other.volumeUUID = "00000000-0000-4000-8000-000000000000"
        var elsewhere = found
        elsewhere.path = mountPath + "/docs"
        for variant in [beneath, other, elsewhere] {
            #expect(!VaultSessionGuard.isSessionMount(variant, of: volume, at: mountPath))
        }
    }

    @Test("the session folder is private only as the user's folder of mode 0700 without an ACL")
    func folderRule() {
        #expect(VaultSessionFolder.isPrivate(mode: S_IFDIR | 0o700, owner: 501, user: 501, hasACL: false))
        #expect(!VaultSessionFolder.isPrivate(mode: S_IFDIR | 0o755, owner: 501, user: 501, hasACL: false))
        #expect(!VaultSessionFolder.isPrivate(mode: S_IFDIR | 0o700, owner: 0, user: 501, hasACL: false))
        #expect(!VaultSessionFolder.isPrivate(mode: S_IFDIR | 0o700, owner: 501, user: 501, hasACL: true))
        #expect(!VaultSessionFolder.isPrivate(mode: S_IFLNK | 0o700, owner: 501, user: 501, hasACL: false))
    }
}

@Suite("Session left by an earlier run")
struct VaultLeftSessionTests {
    private let finished = VaultSessionRecord(
        vaultID: Data(repeating: 1, count: 16), volume: volume, mark: VaultFileMark(size: 10, header: Data(repeating: 2, count: 136)),
        finished: true
    )
    private var unfinished: VaultSessionRecord { VaultSessionRecord(vaultID: finished.vaultID, volume: volume, mark: nil, finished: false) }

    @Test("an attached image with a finished unlock is offered, a saved one removed; one never finished holds nothing")
    func attached() throws {
        let image = try attachedImage()
        #expect(VaultLeftSession.decide(fileExists: true, record: finished, image: image) == .attached(finished))
        var saved = finished
        saved.saved = true
        #expect(VaultLeftSession.decide(fileExists: true, record: saved, image: image) == .saved(saved))
        #expect(VaultLeftSession.decide(fileExists: true, record: unfinished, image: image) == .unfinished(unfinished))
        #expect(VaultLeftSession.decide(fileExists: false, record: finished, image: image) == .attached(finished))
        var unknownMark = finished
        unknownMark.mark = nil
        #expect(VaultLeftSession.decide(fileExists: true, record: unknownMark, image: image) == .attached(unknownMark))
    }

    @Test("an attached image without a readable record is offered, never removed unasked")
    func orphan() throws {
        #expect(VaultLeftSession.decide(fileExists: true, record: nil, image: try attachedImage()) == .orphan)
        #expect(VaultLeftSession.decide(fileExists: false, record: nil, image: try attachedImage()) == .orphan)
    }

    @Test("a detached image of an unsaved session is lost; anything else detached is stale")
    func detached() {
        #expect(VaultLeftSession.decide(fileExists: true, record: finished, image: .detached) == .lost)
        var saved = finished
        saved.saved = true
        #expect(VaultLeftSession.decide(fileExists: true, record: saved, image: .detached) == .stale)
        #expect(VaultLeftSession.decide(fileExists: true, record: nil, image: .detached) == .stale)
        #expect(VaultLeftSession.decide(fileExists: false, record: finished, image: .detached) == .stale)
        #expect(VaultLeftSession.decide(fileExists: true, record: unfinished, image: .detached) == .stale)
        #expect(VaultLeftSession.decide(fileExists: false, record: nil, image: .detached) == .none)
    }

    @Test("an image of another user or listed twice is never touched")
    func foreign() {
        #expect(VaultLeftSession.decide(fileExists: true, record: finished, image: .foreign("x")) == .foreign("x"))
    }

    @Test("the record holds no key and survives its own encoding")
    func record() throws {
        let data = try JSONEncoder().encode(finished)
        #expect(try JSONDecoder().decode(VaultSessionRecord.self, from: data) == finished)
        let keys = Set((try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]).keys)
        #expect(keys == ["vaultID", "volume", "mark", "finished", "saved"])
        #expect(try JSONDecoder().decode(VaultSessionRecord.self, from: try JSONEncoder().encode(unfinished)) == unfinished)
        #expect((try? JSONDecoder().decode(VaultSessionRecord.self, from: Data("{\"vaultID\":\"AQ==\"}".utf8))) == nil)
    }

    @Test("the record names the home folder's link, and one written before it did decodes without it")
    func recordLink() throws {
        var linked = finished
        linked.link = "Trezor 2"
        let data = try JSONEncoder().encode(linked)
        #expect(try JSONDecoder().decode(VaultSessionRecord.self, from: data).link == "Trezor 2")
        var older = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        older["link"] = nil
        let decoded = try JSONDecoder().decode(VaultSessionRecord.self, from: try JSONSerialization.data(withJSONObject: older))
        #expect(decoded == finished && decoded.link == nil)
    }
}

@Suite("Disk and link names")
struct VaultDiskNameTests {
    @Test("the disk is Vault in English, and a taken link name is numbered as Finder numbers a folder")
    func names() {
        #expect(VaultDiskName.current == "Vault")
        #expect(VaultDiskName.numbered("Trezor", attempt: 0) == "Trezor")
        #expect(VaultDiskName.numbered("Trezor", attempt: 1) == "Trezor 2")
        #expect(VaultDiskName.numbered("Vault", attempt: 2) == "Vault 3")
        let all = (0 ..< VaultDiskName.linkAttempts).map { VaultDiskName.numbered("Vault", attempt: $0) }
        #expect(Set(all).count == all.count && all.last == "Vault \(VaultDiskName.linkAttempts)")
        #expect(VaultSessionGuard.isVolumeName("Vault") && VaultSessionGuard.isVolumeName("Trezor"))
    }

    @Test("the names a leftover link is looked for under are the disk's name in every language of the app")
    func everyLanguage() throws {
        let catalog = try Data(contentsOf: Vectors.repoRoot.appending(path: "Vault/Localizable.xcstrings"))
        let strings = try #require((try JSONSerialization.jsonObject(with: catalog) as? [String: Any])?["strings"] as? [String: Any])
        let entry = try #require(strings["Vault"] as? [String: Any])
        let czech = try #require(((entry["localizations"] as? [String: Any])?["cs"] as? [String: Any])?["stringUnit"] as? [String: Any])
        #expect(Set(VaultDiskName.bases) == ["Vault", try #require(czech["value"] as? String)])
    }

    @Test("a link name a record holds counts only if it is one of the disk's names, numbered or not")
    func linkNames() {
        #expect(VaultDiskName.linkNames.count == VaultDiskName.bases.count * VaultDiskName.linkAttempts)
        for name in ["Vault", "Vault 2", "Trezor", "Trezor \(VaultDiskName.linkAttempts)"] {
            #expect(VaultDiskName.isLinkName(name), "\(name)")
        }
        for name in ["", ".", "..", "Vault/..", "../Vault", "/Vault", "Vault 1", "Vault \(VaultDiskName.linkAttempts + 1)", "Documents", "vault"] {
            #expect(!VaultDiskName.isLinkName(name), "\(name)")
        }
    }
}

@Suite("A lock's own unmount racing an eject")
struct VaultUnmountRaceTests {
    @Test("a volume gone under the lock's unmount goes on or starts over as the eject's lock, and only then")
    func decide() {
        #expect(VaultUnmountRace.decide(.unmounted, ejecting: false, mayRestart: false) == .goOn)
        #expect(VaultUnmountRace.decide(.detached, ejecting: false, mayRestart: true) == .startOver)
        #expect(VaultUnmountRace.decide(.detached, ejecting: true, mayRestart: false) == .fail, "restarts are bounded")
        #expect(VaultUnmountRace.decide(.unknown("half gone"), ejecting: true, mayRestart: true) == .startOver)
        #expect(VaultUnmountRace.decide(.unknown("half gone"), ejecting: false, mayRestart: true) == .fail)
        for writable in [true, false] {
            #expect(VaultUnmountRace.decide(.mounted(path: mountPath, writable: writable), ejecting: true, mayRestart: true) == .fail)
            #expect(VaultUnmountRace.decide(.mounted(path: "/Volumes/Vault", writable: writable), ejecting: true, mayRestart: true) == .fail)
        }
    }
}

@Suite("The app's own unmount without force")
struct VaultUnmountStepTests {
    @Test("the kernel's unmount is done, or asks DiskArbitration once it finds the volume busy, or fails")
    func kernel() {
        #expect(VaultKernelUnmount.decide(0) == .unmounted)
        #expect(VaultKernelUnmount.decide(EBUSY) == .askDiskArbitration)
        #expect(VaultKernelUnmount.decide(EINVAL) == .failed(EINVAL))
        #expect(VaultKernelUnmount.decide(EPERM) == .failed(EPERM))
    }

    @Test("an unmount through diskutil counts by the volume's state after it, never by its words")
    func diskutil() {
        #expect(VaultDiskutilUnmount.decide(.unmounted, stopped: false) == .unmounted)
        #expect(VaultDiskutilUnmount.decide(.detached, stopped: false) == .unmounted)
        #expect(VaultDiskutilUnmount.decide(.unmounted, stopped: true) == .unmounted, "an unmount done before the stop is done")
        #expect(VaultDiskutilUnmount.decide(.mounted(path: mountPath, writable: true), stopped: false) == .busy(path: mountPath))
        #expect(VaultDiskutilUnmount.decide(.mounted(path: "/Volumes/Vault", writable: false), stopped: false) == .busy(path: "/Volumes/Vault"))
        #expect(VaultDiskutilUnmount.decide(.mounted(path: mountPath, writable: true), stopped: true) == .stopped)
        #expect(VaultDiskutilUnmount.decide(.unknown("no answer"), stopped: false) == .unknown("no answer"))
        #expect(VaultDiskutilUnmount.decide(.unknown("no answer"), stopped: true) == .stopped)
    }
}

@Suite("Writable mount of a saved session")
struct VaultWritableMountTests {
    private final class Steps {
        var log: [String] = []
    }

    private var saved: VaultSessionRecord {
        var record = VaultSessionRecord(vaultID: Data(repeating: 1, count: 16), volume: volume, mark: nil, finished: true)
        record.saved = true
        return record
    }

    @Test("the record says unsaved before the volume is mounted writable")
    func recordFirst() async {
        let steps = Steps()
        let mounted = await VaultWritableMount.run(saved, save: { record in
            steps.log.append(record.saved ? "record saved" : "record unsaved")
            return true
        }, mount: {
            steps.log.append("mount")
            return true
        })
        #expect(mounted)
        #expect(steps.log == ["record unsaved", "mount"])
    }

    @Test("a record that cannot be written keeps the volume from being mounted writable")
    func noRecordNoMount() async {
        let steps = Steps()
        let mounted = await VaultWritableMount.run(saved, save: { _ in false }, mount: {
            steps.log.append("mount")
            return true
        })
        #expect(!mounted && steps.log.isEmpty)
        let failed = await VaultWritableMount.run(saved, save: { _ in true }, mount: { false })
        #expect(!failed)
    }
}

@Suite("Session fill and staged file")
struct VaultSessionFillTests {
    private static let password = "session-fill-password"

    private static func vault(_ items: [(VaultEntry, Data)]) throws -> (MemoryInput, OpenedVault) {
        let writer = VaultWriter(iterations: 100_000)
        let created = try writer.create(password: password, to: MemoryOutput())
        let output = MemoryOutput()
        _ = try writer.save(over: created.header, key: created.key, to: output) { try writeArchive(items, to: $0) }
        let input = MemoryInput(output.data)
        return (input, try VaultContainer.open(input, password: password))
    }

    private struct Failed: Error {}

    private final class Calls {
        var discarded: [Int] = []
    }

    @Test("every failure after the image exists discards it; a failure before or a success does not")
    func cleanup() async throws {
        let calls = Calls()
        let made = try await VaultSessionFill.run(
            create: { 7 }, fill: { _ in VaultSnapshot(VaultScan(entries: [], nanoseconds: [], foreignDotUnderscore: [])) },
            discard: { calls.discarded.append($0) }
        )
        #expect(made.0 == 7 && calls.discarded.isEmpty)
        await #expect(throws: Failed.self) {
            try await VaultSessionFill.run(create: { 8 }, fill: { _ in throw Failed() }, discard: { calls.discarded.append($0) })
        }
        #expect(calls.discarded == [8])
        await #expect(throws: Failed.self) {
            try await VaultSessionFill.run(create: { () throws -> Int in throw Failed() }, fill: { _ in throw Failed() }, discard: { calls.discarded.append($0) })
        }
        #expect(calls.discarded == [8])
    }

    @Test("a damaged vault fails the one pass part way, and its volume is discarded with what landed")
    func damaged() async throws {
        let big = Data((0 ..< 3 * VaultContainer.segmentSize).map { UInt8(truncatingIfNeeded: $0 * 7) })
        let (input, opened) = try Self.vault([fileEntry("a.txt", "first"), fileEntry("z.bin", bytes: big)])
        var flipped = input.data
        flipped[flipped.count - 1] ^= 1
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let calls = Calls()
        await #expect(throws: VaultError.corrupt) {
            try await VaultSessionFill.run(
                create: { 1 },
                fill: { _ in try VaultSessionFill.fill(MemoryInput(flipped), header: opened.header, key: opened.key, into: try folderDescriptor(folder)) },
                discard: { calls.discarded.append($0) }
            )
        }
        #expect(calls.discarded == [1])
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "a.txt").path(percentEncoded: false)))
    }

    @Test("the staged file checks out only with the sealed header and the archive's length")
    func staged() throws {
        let writer = VaultWriter(iterations: 100_000)
        let created = try writer.create(password: Self.password, to: MemoryOutput())
        let items = [fileEntry("a.txt", "one")]
        let plan = try VaultArchive.plan(items.map(\.0))
        let output = MemoryOutput()
        let sealed = try writer.save(over: created.header, key: created.key, to: output) { try writeArchive(items, to: $0) }
        let head = output.data.prefix(VaultContainer.headerSize)
        #expect(VaultStagedCheck.isValid(head: head, size: output.data.count, sealed: sealed.header, archiveSize: plan.size))
        #expect(!VaultStagedCheck.isValid(head: head, size: output.data.count - 1, sealed: sealed.header, archiveSize: plan.size))
        #expect(!VaultStagedCheck.isValid(head: head, size: output.data.count, sealed: created.header, archiveSize: plan.size))
        #expect(!VaultStagedCheck.isValid(head: Data(count: 136), size: output.data.count, sealed: sealed.header, archiveSize: plan.size))
        #expect(!VaultStagedCheck.isValid(head: head.prefix(100), size: output.data.count, sealed: sealed.header, archiveSize: plan.size))
        #expect(VaultFileMark(sealed) == (try VaultFileMark(MemoryInput(output.data))))
    }

    @Test("a file is flushed, without fsync answering, through a writing and a reading descriptor")
    func flushed() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "staged.cuevault")
        let output = try openFile(url, write: true)
        try output.write(Data("sealed".utf8))
        #expect(output.sync() == VaultFlush(code: 0))
        #expect(try openFile(url).sync() == VaultFlush(code: 0), "the file in place is flushed through a descriptor that only reads")
    }

    @Test("fsync answers for F_FULLFSYNC unless that failed with a write error")
    func flushDecision() {
        var plain = 0
        #expect(VaultFlush.run(full: { 0 }, plain: { plain += 1; return EIO }) == VaultFlush(code: 0))
        for code in [EIO, ENOSPC, EDQUOT] {
            #expect(VaultFlush.run(full: { code }, plain: { plain += 1; return 0 }) == VaultFlush(code: code))
        }
        #expect(plain == 0, "fsync is asked neither after a flush that went well nor after a failed write")
        for code in [ENOTTY, ENOTSUP, EINVAL] {
            #expect(VaultFlush.run(full: { code }, plain: { 0 }) == VaultFlush(code: 0, refused: code))
            #expect(VaultFlush.run(full: { code }, plain: { EIO }) == VaultFlush(code: EIO, refused: code))
        }
    }

    @Test("a flush interrupted by a signal is made again, and any other failure gives its errno")
    func flushInterrupted() {
        var calls = 0
        let code = VaultFlush.code {
            calls += 1
            guard calls < 3 else { return 0 }
            errno = EINTR
            return -1
        }
        #expect(code == 0)
        #expect(calls == 3)
        #expect(VaultFlush.code { errno = EBADF; return -1 } == EBADF)
    }
}

@Suite("Spotlight on the session's volume")
struct SpotlightCheckTests {
    private static func read(_ output: String, exit: Int32 = 0, stopped: Bool = false, summary: String = "") -> SpotlightCheck {
        SpotlightCheck.read(exit: exit, stopped: stopped, output: output, summary: summary)
    }

    @Test("indexing is on only where mdutil says so")
    func answers() {
        #expect(Self.read("/path/Mount:\n\tIndexing enabled. \n") == .indexing)
        #expect(Self.read("/path/Mount:\n\tIndexing disabled.\n") == .off)
        #expect(Self.read("/path/Mount:\n\tIndexing and searching disabled.\n") == .off)
        #expect(Self.read("Spotlight server is disabled.\n") == .off)
    }

    @Test("a run that was stopped or did not end well leaves the state unknown, whatever it printed")
    func unknown() {
        #expect(Self.read("", exit: -1, summary: "No such file or directory") == .unchecked("No such file or directory"))
        #expect(Self.read("/path/Mount:\n\tIndexing disabled.\n", exit: 1, summary: "usage") == .unchecked("usage"))
        #expect(Self.read("", exit: -15, summary: "") == .unchecked(""))
        #expect(Self.read("/path/Mount:\n\tIndexing disabled.\n", stopped: true, summary: "stopped") == .unchecked("stopped"))
        #expect(Self.read("", exit: -15, stopped: true, summary: "stopped") == .unchecked("stopped"))
    }

    @Test("mdutil's own errors come with status 0 and do not say indexing is on")
    func ownErrors() {
        #expect(Self.read("/dev/null:\n\tError: unknown indexing state.\n") == .off)
        #expect(Self.read("", summary: "Error: invalid path `/path/Mount'.") == .off)
    }
}
