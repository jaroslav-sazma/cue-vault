import AppKit
import Darwin
import Foundation
import IOKit
import Synchronization
import os

// Where Cue Vault keeps its own files on the Mac.
nonisolated enum VaultPlaces {
    static let root = URL.applicationSupportDirectory.appending(path: "Cue Vault", directoryHint: .isDirectory)
    static var session: URL { root.appending(path: "Session", directoryHint: .isDirectory) }
    static var unsaved: URL { root.appending(path: "Unsaved", directoryHint: .isDirectory) }
    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
}

nonisolated enum SessionDiskError: Error, Equatable, Sendable {
    case folder(String)
    // The check before a disk-changing command failed, so nothing ran.
    case refused(String)
    case failed(String)
    // The user stopped a tool that did not answer.
    case stopped(String)
    // Something lies in the bare mount point, which a mount would hide.
    case notEmpty(String)

    var message: String {
        switch self {
        case .folder(let detail): String(localized: "The folder the vault opens in is not private: \(detail)")
        case .notEmpty(let path): String(localized: "The Mount folder the vault's disk opens in is not empty: \(path). Move what is in it elsewhere.")
        case .refused(let detail): String(localized: "The disk was left alone, as it could not be confirmed as the vault's own: \(detail)")
        case .failed(let detail): String(localized: "The vault's disk could not be set up: \(detail)")
        case .stopped(let detail): detail
        }
    }
}

nonisolated enum UnmountOutcome: Equatable, Sendable {
    case unmounted
    // A file on the volume is open; `process` is the first program found holding one.
    case busy(process: String?)
    case unverified(String)
    // The kernel refused it for another reason than an open file.
    case failed(String)
    case stopped(String)
}

// Where Finder shows the unlocked vault. A window whose target is the volume's root opens bare,
// without toolbar and sidebar, so none ever is: Finder reveals the home folder's link instead, from
// which a double-click shows the disk in that ordinary window.
nonisolated enum VaultFinderTarget: Equatable, Sendable {
    case link(URL)
    // No link could be made: the home folder, whose sidebar lists the disk.
    case folder(URL)
}

nonisolated enum EjectOutcome: Equatable, Sendable {
    // Only once the image is no longer attached.
    case ejected
    case busy(String)
    case unverified(String)
    case stopped(String)
}

// The session's disk: an encrypted, dynamically sized ASIF image in the private Session folder,
// created by macOS for each unlock with a one-time passphrase that lives only in memory, attached
// with its one volume at the folder's mount point and never under /Volumes, shown by Finder as any
// disk while writable and hidden from it while read-only or taken over from an earlier run, and
// ejected and deleted at the lock. The volume has ownership off, so the folder is what keeps every
// other account out; it is checked before every create, attach and mount.
nonisolated enum SessionDisk {
    nonisolated enum Attach: Equatable, Sendable {
        // A new image, its one volume of this name, mounted writable at the mount point.
        case new(volumeName: String)
        // One attached again, which has to bring back this volume, whatever its name now, and is
        // mounted read-only.
        case again(uuid: String)
    }

    private static let log = Logger(subsystem: "app.cue.vault", category: "vault")

    static var folder: URL { VaultPlaces.session }
    static var imageFile: URL { folder.appending(path: "session.asif", directoryHint: .notDirectory) }
    static var mountPoint: URL { folder.appending(path: "Mount", directoryHint: .isDirectory) }
    private static var recordFile: URL { folder.appending(path: "session.json", directoryHint: .notDirectory) }

    static var imagePath: String { imageFile.path(percentEncoded: false) }
    static var mountPath: String { mountPoint.path(percentEncoded: false) }

    // MARK: The folder

    static func prepareFolder() throws(SessionDiskError) {
        let path = folder.path(percentEncoded: false)
        var info = stat()
        if lstat(path, &info) != 0 {
            do {
                try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            } catch {
                throw .folder(error.localizedDescription)
            }
            guard mkdir(path, 0o700) == 0 || errno == EEXIST else { throw .folder(String(cString: strerror(errno))) }
        }
        guard isFolderPrivate else { throw .folder(String(localized: "\(path) must be a folder of yours that only you can open (0700).")) }
        if lstat(mountPath, &info) != 0 {
            guard mkdir(mountPath, closedMode) == 0 else { throw .folder(String(cString: strerror(errno))) }
        } else if info.st_mode & S_IFMT != S_IFDIR {
            throw .folder(String(localized: "\(mountPath) is not a folder."))
        }
    }

    // Checked before every create, as the exclusion is an extended attribute that a copy or a restore
    // of the folder may drop. Read from the attribute itself: isExcludedFromBackupKey reads back false
    // right after it was set, and an excluded parent says nothing of the folder.
    static func keepOutOfBackups() {
        let path = folder.path(percentEncoded: false)
        func excluded() -> Bool { getxattr(path, "com.apple.metadata:com_apple_backup_excludeItem", nil, 0, 0, XATTR_NOFOLLOW) > 0 }
        guard !excluded() else { return }
        var url = URL(filePath: path, directoryHint: .isDirectory)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        if excluded() {
            log.info("session folder excluded from Time Machine")
        } else {
            log.error("session folder not excluded from Time Machine")
        }
    }

    // While nothing is mounted on it, the mount point is a folder on the startup disk, closed (0500) so
    // that nothing can be put into it there; it is opened (0700) right before a mount, and only while
    // it is empty, and closed again once the volume is gone from it. Show Folder opens it too, so the
    // user can move out what a mount refused to hide; the next mount attempt closes it again.
    private static let closedMode: mode_t = 0o500
    private static let openMode: mode_t = 0o700
    // Finder leaves one in a folder it merely showed, so after Show Folder it does not count.
    private static let finderJunk = Array(".DS_Store".utf8)

    private static func withBareMountPoint<T>(_ body: (Int32) throws(SessionDiskError) -> T) throws(SessionDiskError) -> T {
        let descriptor = open(mountPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw .folder("\(mountPath): \(String(cString: strerror(errno)))") }
        defer { close(descriptor) }
        var point = stat()
        var parent = stat()
        guard fstat(descriptor, &point) == 0, lstat(folder.path(percentEncoded: false), &parent) == 0 else {
            throw .folder("\(mountPath): \(String(cString: strerror(errno)))")
        }
        guard point.st_dev == parent.st_dev else { throw .failed(String(localized: "Something is mounted at \(mountPath) already.")) }
        return try body(descriptor)
    }

    private static func openMountPoint() throws(SessionDiskError) {
        try withBareMountPoint { (descriptor: Int32) throws(SessionDiskError) in
            let listed = dup(descriptor)
            guard listed >= 0, let stream = fdopendir(listed) else {
                if listed >= 0 { close(listed) }
                throw .folder(String(localized: "\(mountPath) could not be read."))
            }
            defer { closedir(stream) }
            var junk = false
            var foreign = false
            while let entry = readdir(stream) {
                let name = withUnsafeBytes(of: entry.pointee.d_name) { Array($0.prefix(Int(entry.pointee.d_namlen))) }
                if name == finderJunk {
                    junk = true
                } else if name != [0x2e] && name != [0x2e, 0x2e] {
                    foreign = true
                }
            }
            guard !foreign else {
                _ = fchmod(descriptor, closedMode)
                throw .notEmpty(mountPath)
            }
            guard fchmod(descriptor, openMode) == 0 else { throw .folder("\(mountPath): \(String(cString: strerror(errno)))") }
            var info = stat()
            if junk, fstatat(descriptor, ".DS_Store", &info, AT_SYMLINK_NOFOLLOW) != 0 || info.st_mode & S_IFMT != S_IFREG
                || unlinkat(descriptor, ".DS_Store", 0) != 0 {
                _ = fchmod(descriptor, closedMode)
                throw .notEmpty(mountPath)
            }
        }
    }

    // For Show Folder: opened only while nothing is mounted on it.
    static func openMountFolder() -> URL? {
        do {
            try withBareMountPoint { (descriptor: Int32) throws(SessionDiskError) in
                guard fchmod(descriptor, openMode) == 0 else { throw .folder(String(cString: strerror(errno))) }
            }
            return mountPoint
        } catch {
            log.error("mount point not opened for the user: \(error.message, privacy: .public)")
            return nil
        }
    }

    static func closeMountPoint() {
        var info = stat()
        guard lstat(mountPath, &info) == 0 else {
            unlinkHome()
            return
        }
        // Nothing is changed through a folder that may lead elsewhere, as at an unlock whose
        // prepareFolder refused it.
        guard isFolderPrivate else {
            log.error("mount point left as it is: the session folder is not private")
            return
        }
        do {
            try withBareMountPoint { (descriptor: Int32) throws(SessionDiskError) in
                if fchmod(descriptor, closedMode) != 0 { log.error("mount point not closed: \(String(cString: strerror(errno)), privacy: .public)") }
            }
            unlinkHome()
        } catch {
            log.info("mount point left as it is: \(error.message, privacy: .public)")
        }
    }

    // While the volume is mounted writable at the mount point and Finder shows it, a link in the home
    // folder leads to it, named as the disk (VaultDiskName) or, while something of the user's bears
    // that name, numbered as Finder numbers a copy. The session record names it, rewritten before the
    // link is made where a record exists already. Only a link to exactly mountPath counts as ours: a
    // file, folder or other link of any of these names is the user's and is never touched.
    private static let linkName = Mutex<String?>(nil)
    // Off for a session taken over from an earlier run, from the start's look for one until the next
    // unlock: its volume gets no link and counts as not shown, also while a takeover whose unmount was
    // refused left it browsable, as an eject through Finder would lose it.
    private static let linkAllowed = Mutex(true)

    static func allowLink(_ allowed: Bool) {
        linkAllowed.withLock { $0 = allowed }
        if !allowed { unlinkHome() }
    }

    private static func linkPath(_ name: String) -> String {
        VaultPlaces.home.appending(path: name, directoryHint: .notDirectory).path(percentEncoded: false)
    }

    private static func isOurLink(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK else { return false }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = readlink(path, &buffer, buffer.count)
        guard count > 0, count < buffer.count else { return false }
        return String(decoding: buffer[..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self) == mountPath
    }

    // Ours and in place; nil otherwise.
    private static var homeLink: URL? {
        guard let name = linkName.withLock({ $0 }), isOurLink(linkPath(name)) else { return nil }
        return URL(filePath: linkPath(name), directoryHint: .notDirectory)
    }

    private static func remember(_ name: String?) {
        linkName.withLock { $0 = name }
        if let name, var record = record(), record.link != name {
            record.link = name
            save(record)
        }
    }

    // A hidden or read-only volume Finder does not open, not even through the link.
    private static func linkHome(_ volume: VaultSessionVolume) {
        guard isShown(volume), homeLink == nil else { return }
        let base = VaultDiskName.current
        for attempt in 0 ..< VaultDiskName.linkAttempts {
            let name = VaultDiskName.numbered(base, attempt: attempt)
            let path = linkPath(name)
            if isOurLink(path) {
                remember(name)
                removeLinks(except: name)
                return
            }
            var info = stat()
            guard lstat(path, &info) != 0, errno == ENOENT else { continue }
            remember(name)
            if symlink(mountPath, path) == 0 {
                removeLinks(except: name)
                return
            }
            let code = errno
            remember(nil)
            guard code == EEXIST else {
                log.error("home folder link not made: \(String(cString: strerror(code)), privacy: .public)")
                return
            }
        }
        log.info("home folder link not made: every name for it is taken")
    }

    // Every name a link of ours may bear, in either language — a crash may have come between the link
    // and its record, or before its removal, in a run that spoke the other — of which only a link to
    // exactly mountPath is removed.
    private static func removeLinks(except kept: String? = nil) {
        for name in VaultDiskName.linkNames where name != kept && isOurLink(linkPath(name)) {
            if unlink(linkPath(name)) != 0 { log.error("home folder link not removed: \(String(cString: strerror(errno)), privacy: .public)") }
        }
    }

    private static func unlinkHome() {
        linkName.withLock { $0 = nil }
        removeLinks()
    }

    // nil unless the volume is mounted writable at the mount point and shown by Finder.
    static func finderTarget(_ volume: VaultSessionVolume) -> VaultFinderTarget? {
        guard isShown(volume) else { return nil }
        linkHome(volume)
        if let link = homeLink { return .link(link) }
        log.info("no home folder link to reveal; showing the home folder")
        return .folder(VaultPlaces.home)
    }

    private static var isFolderPrivate: Bool {
        let path = folder.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        let acl = acl_get_link_np(path, ACL_TYPE_EXTENDED)
        if let acl { acl_free(UnsafeMutableRawPointer(acl)) }
        return VaultSessionFolder.isPrivate(mode: info.st_mode, owner: info.st_uid, user: getuid(), hasACL: acl != nil)
    }

    private static var mountPointReady: Bool {
        var info = stat()
        return isFolderPrivate && lstat(mountPath, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    static var imageExists: Bool {
        var info = stat()
        return lstat(imagePath, &info) == 0
    }

    // A regular file of the user's, with no other name.
    private static var imageIsOurs: Bool {
        var info = stat()
        return lstat(imagePath, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_uid == getuid() && info.st_nlink == 1
    }

    // MARK: The record

    static func record() -> VaultSessionRecord? {
        guard let data = try? Data(contentsOf: recordFile) else { return nil }
        return try? JSONDecoder().decode(VaultSessionRecord.self, from: data)
    }

    // With the name of the link this run made, which the engine's records leave to this file.
    @discardableResult
    static func save(_ record: VaultSessionRecord) -> Bool {
        var record = record
        if let name = linkName.withLock({ $0 }) { record.link = name }
        do {
            try JSONEncoder().encode(record).write(to: recordFile, options: [.atomic])
            return true
        } catch {
            log.error("session record not written: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    // MARK: Identity

    // What the IORegistry says of the session file; nil when it cannot be read.
    static func image() -> VaultSessionImage? {
        let started = ContinuousClock.now
        let images = imageDevices()
        defer { log.debug("IORegistry lookup\(images == nil ? ", failed" : "", privacy: .public): \((ContinuousClock.now - started).logSeconds, privacy: .public)") }
        return images.map { VaultSessionImage.find($0, file: canonical(imagePath), user: getuid()) }
    }

    private static func imageDevices() -> [VaultImageDevice]? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDiskImageDevice"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var found: [VaultImageDevice] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            found.append(VaultImageDevice(
                imagePath: imagePath(of: service), ownerUID: (property(service, "owner-uid") as? NSNumber)?.intValue,
                bsdNames: bsdNames(below: service)
            ))
        }
        return found
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> AnyObject? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func imagePath(of service: io_registry_entry_t) -> String? {
        let value = property(service, "DiskImageURL")
        let url = (value as? URL) ?? (value as? String).flatMap { URL(string: $0) }
        guard let url, url.isFileURL else { return nil }
        return canonical(url.path(percentEncoded: false))
    }

    private static func bsdNames(below service: io_registry_entry_t) -> [String] {
        var children: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(service, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &children) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(children) }
        var names: [String] = []
        while case let child = IOIteratorNext(children), child != 0 {
            defer { IOObjectRelease(child) }
            if let name = property(child, "BSD Name") as? String { names.append(name) }
        }
        return names
    }

    private static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return URL(filePath: path).standardizedFileURL.path(percentEncoded: false) }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    // The facts one disk-changing command is checked against, read right before it.
    private static func facts(_ volume: VaultSessionVolume, for verb: String) async -> Result<(info: Data, image: VaultSessionImage), SessionDiskError> {
        let started = ContinuousClock.now
        defer { log.debug("identity check before \(verb, privacy: .public): \((ContinuousClock.now - started).logSeconds, privacy: .public)") }
        guard let image = image() else { return .failure(.refused(String(localized: "the list of attached disk images could not be read"))) }
        let info = await Diskutil.info(volume.uuid)
        if info.stopped { return .failure(.stopped(info.summary)) }
        return .success((info.output, image))
    }

    // MARK: What an earlier run left

    // A link an earlier run made is known by its record from here on.
    static func left() -> VaultLeftSession {
        let record = record()
        if let link = record?.link, VaultDiskName.isLinkName(link) { linkName.withLock { $0 = $0 ?? link } }
        guard imageExists || record != nil else { return .none }
        guard let image = image() else { return .foreign(String(localized: "the list of attached disk images could not be read")) }
        return VaultLeftSession.decide(fileExists: imageExists, record: record, image: image)
    }

    // The session's volume from the attached image alone, for one whose record is missing: the one
    // APFS volume among its devices.
    static func discover() async -> VaultSessionVolume? {
        guard case .attached(let devices)? = image() else { return nil }
        var found: [VaultSessionVolume] = []
        for device in devices.sorted() where VaultSessionGuard.isSliceName(device) {
            if case .found(let info) = VaultSessionPlist.volume(await Diskutil.info(device).output), info.apfs, info.diskImage,
               VaultSessionGuard.isUUID(info.uuid) {
                found.append(VaultSessionVolume(uuid: info.uuid, device: info.device))
            }
        }
        return found.count == 1 ? found[0] : nil
    }

    // The record first, so that a crash in between leaves an image without one, which counts as stale.
    @discardableResult
    static func deleteFiles() -> Bool {
        guard image() == .detached else { return false }
        closeMountPoint()
        guard isFolderPrivate else {
            var info = stat()
            guard imageExists || lstat(recordFile.path(percentEncoded: false), &info) == 0 else { return true }
            log.error("session files not deleted: the session folder is not private")
            return false
        }
        try? FileManager.default.removeItem(at: recordFile)
        guard imageExists else { return true }
        guard imageIsOurs, unlink(imagePath) == 0 else {
            log.error("session image not deleted")
            return false
        }
        return true
    }

    // MARK: Room

    static func hostFree() -> Int? {
        VaultFiles.freeSpace(near: folder)
    }

    // MARK: Changes

    // Only where nothing is: the file left by a run that crashed is never written over.
    static func create(gibibytes: Int, volumeName: String, key: SessionKey) async throws(SessionDiskError) {
        try prepareFolder()
        keepOutOfBackups()
        let command: VerifiedDiskCommand
        do {
            command = try VaultSessionGuard.create(
                file: imagePath, folderPrivate: isFolderPrivate, fileExists: imageExists, gibibytes: gibibytes, volumeName: volumeName
            )
        } catch {
            throw .refused(error.reason)
        }
        let made = await Diskutil.run(command, passphrase: key)
        if made.stopped { throw .stopped(made.summary) }
        guard made.status == 0, imageIsOurs else { throw .failed(made.summary) }
        log.info("session image created, \(gibibytes, privacy: .private) GiB")
    }

    // A new image is attached and mounted at the mount point in one step; one attached again, without
    // a mount and then mounted read-only, so the device stays writable. The volume's UUID is read from
    // the device the attach named, and everything checked again by that UUID. An image attached again
    // names the UUID it must bring back, as its volume may have been renamed since.
    static func attach(key: SessionKey, _ expected: Attach) async throws(SessionDiskError) -> VaultSessionVolume {
        let readOnly: Bool
        let volumeName: String?
        let uuid: String?
        switch expected {
        case .new(let name):
            (readOnly, volumeName, uuid) = (false, name, nil)
        case .again(let recorded):
            (readOnly, volumeName, uuid) = (true, nil, recorded)
        }
        try prepareFolder()
        guard let image = image() else { throw .refused(String(localized: "the list of attached disk images could not be read")) }
        let command: VerifiedDiskCommand
        do {
            command = try VaultSessionGuard.attach(
                file: imagePath, fileIsOurs: imageIsOurs, image: image, mountPoint: mountPath, mountPointReady: mountPointReady,
                readOnly: readOnly
            )
        } catch {
            throw .refused(error.reason)
        }
        if !readOnly { try openMountPoint() }
        // Closed again on every failure; a no-op while something did get mounted on it.
        do throws(SessionDiskError) {
            let attached = await Diskutil.run(command, passphrase: key)
            guard !attached.stopped, attached.status == 0, let found = VaultSessionPlist.attachment(attached.output, volumeName: volumeName) else {
                throw attached.stopped ? .stopped(attached.summary) : .failed(attached.summary)
            }
            guard case .found(let info) = VaultSessionPlist.volume(await Diskutil.info(found.volumeDevice).output) else {
                throw .failed(String(localized: "The new volume could not be read."))
            }
            var volume = VaultSessionVolume(uuid: info.uuid, device: info.device)
            guard case .attached(let devices)? = self.image(), found.devices.isSubset(of: devices) else {
                throw .refused(String(localized: "the attached devices are not the session image's"))
            }
            if let uuid, !VaultSessionGuard.sameUUID(info.uuid, uuid) { throw .refused(String(localized: "another volume came back")) }
            if readOnly {
                guard await state(&volume) == .unmounted else { throw .failed(String(localized: "The disk is not mounted as asked.")) }
                try await mount(&volume, readOnly: true)
            } else {
                guard case .mounted(let at, true) = await state(&volume), samePath(at, mountPath) else {
                    throw .failed(String(localized: "The disk is not mounted as asked."))
                }
            }
            linkHome(volume)
            log.info("session image attached\(readOnly ? ", read-only" : "", privacy: .public)")
            return volume
        } catch {
            closeMountPoint()
            throw error
        }
    }

    static func state(_ volume: inout VaultSessionVolume) async -> SessionState {
        let started = ContinuousClock.now
        defer { log.debug("state check: \((ContinuousClock.now - started).logSeconds, privacy: .public)") }
        guard let image = image() else { return .unknown(String(localized: "the list of attached disk images could not be read")) }
        switch image {
        case .detached: return .detached
        case .foreign(let reason): return .unknown(reason)
        case .attached: break
        }
        let info = await Diskutil.info(volume.uuid)
        if info.stopped { return .unknown(info.summary) }
        do {
            let found = try VaultSessionGuard.verify(volume, info: info.output, image: image)
            volume.device = found.device
            guard let path = found.mountPoint else { return .unmounted }
            // Every flow passes here while mounted, so a link the user removed meanwhile comes back.
            if found.writable, samePath(path, mountPath) { linkHome(volume) }
            return .mounted(path: path, writable: found.writable)
        } catch {
            return .unknown(error.reason)
        }
    }

    // Without force straight through the kernel, so no other app is asked first and none can hold it
    // up, and through diskutil only when the kernel finds it busy (VaultKernelUnmount); by force
    // through diskutil, which tells every app the disk is going. Wherever the volume is mounted — at
    // the mount point or where someone else mounted it — the kernel's unmount is checked by a
    // descriptor opened there, closed again before the call, as the descriptor would hold the volume
    // itself.
    static func unmount(_ volume: VaultSessionVolume, force: Bool) async -> UnmountOutcome {
        if force { return await forcedUnmount(volume) }
        let verified: VerifiedUnmount
        switch await facts(volume, for: "unmount") {
        case .failure(.stopped(let reason)): return .stopped(reason)
        case .failure(let error): return .unverified(error.message)
        case .success(let facts):
            guard case .found(let described) = VaultSessionPlist.volume(facts.info) else {
                return .unverified(String(localized: "diskutil does not describe the volume"))
            }
            guard let place = described.mountPoint else {
                closeMountPoint()
                return .unmounted
            }
            let path = canonical(place)
            var seen: VaultMountedFileSystem?
            do {
                _ = try VaultDirectory.open(path) { found in
                    seen = found
                    return true
                }
                guard let seen else { throw VaultDirectoryError.notTheVolume }
                verified = try VaultSessionGuard.unmount(
                    volume, at: path, mounted: seen, info: facts.info, image: facts.image, resolve: canonical
                )
            } catch let error as VaultDiskRefusal {
                return .unverified(error.reason)
            } catch {
                return .unverified((error as? VaultDirectoryError)?.message ?? error.localizedDescription)
            }
        }
        switch VaultKernelUnmount.decide(await Diskutil.unmount(verified)) {
        case .unmounted:
            closeMountPoint()
            await awaitUnmounted(volume)
            return .unmounted
        case .askDiskArbitration:
            log.info("session volume busy for the kernel; asking DiskArbitration")
            return await politeUnmount(volume)
        case .failed(let code):
            log.error("session volume not unmounted: \(String(cString: strerror(code)), privacy: .public)")
            return .failed(String(cString: strerror(code)))
        }
    }

    // diskutil returns once DiskArbitration has noticed the unmount, so no wait follows it.
    private static func politeUnmount(_ volume: VaultSessionVolume) async -> UnmountOutcome {
        let command: VerifiedDiskCommand
        switch await facts(volume, for: "unmount through DiskArbitration") {
        case .failure(.stopped(let reason)): return .stopped(reason)
        case .failure(let error): return .unverified(error.message)
        case .success(let facts):
            do {
                command = try VaultSessionGuard.politeUnmount(volume, info: facts.info, image: facts.image)
            } catch {
                return .unverified(error.reason)
            }
        }
        let outcome = await afterDiskutil(Diskutil.run(command), volume)
        if outcome == .unmounted { log.info("session volume unmounted by DiskArbitration") }
        return outcome
    }

    // diskutil's messages follow LC_ALL=C, but the outcome is read from the volume's state afterwards.
    private static func afterDiskutil(_ result: ToolResult, _ volume: VaultSessionVolume) async -> UnmountOutcome {
        var current = volume
        switch VaultDiskutilUnmount.decide(await state(&current), stopped: result.stopped) {
        case .unmounted:
            closeMountPoint()
            return .unmounted
        case .busy(let path):
            let process = holder(of: canonical(path))
            log.info("session volume unmount refused\(process.map { ", held by \($0)" } ?? "", privacy: .public): \(result.summary, privacy: .public)")
            return .busy(process: process)
        case .stopped:
            return .stopped(result.summary)
        case .unknown(let reason):
            return .unverified(reason)
        }
    }

    // An unmount that did not go through DiskArbitration — the app's own, or one of another program's
    // that went to the kernel too — reaches diskutil only once DiskArbitration has noticed it, and
    // until then diskutil still gives the mount point, which the check of a mount or an eject right
    // after refuses. Asked again for at most 2 s; a volume still described as mounted after that is
    // left to that check.
    static func awaitUnmounted(_ volume: VaultSessionVolume) async {
        let started = ContinuousClock.now
        while true {
            let info = await Diskutil.info(volume.uuid)
            guard !info.stopped, case .found(let found) = VaultSessionPlist.volume(info.output), found.mountPoint != nil else { break }
            guard ContinuousClock.now - started < .seconds(2) else {
                log.info("diskutil still describes the volume as mounted")
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        log.debug("wait for the unmount to show: \((ContinuousClock.now - started).logSeconds, privacy: .public)")
    }

    private static func forcedUnmount(_ volume: VaultSessionVolume) async -> UnmountOutcome {
        let command: VerifiedDiskCommand
        switch await facts(volume, for: "unmount force") {
        case .failure(.stopped(let reason)): return .stopped(reason)
        case .failure(let error): return .unverified(error.message)
        case .success(let facts):
            do {
                command = try VaultSessionGuard.forcedUnmount(volume, info: facts.info, image: facts.image)
            } catch {
                return .unverified(error.reason)
            }
        }
        return await afterDiskutil(Diskutil.run(command), volume)
    }

    // The first program of this user found holding something on the volume mounted at `path`, as
    // libproc sees it; a watch for changes only (O_EVTONLY), as Finder keeps, does not hold it.
    private static func holder(of path: String) -> String? {
        let flags = UInt32(PROC_LISTPIDSPATH_PATH_IS_VOLUME | PROC_LISTPIDSPATH_EXCLUDE_EVTONLY)
        let needed = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path, flags, nil, 0)
        guard needed > 0 else { return nil }
        var pids = [Int32](repeating: 0, count: Int(needed) / MemoryLayout<Int32>.size + 32)
        let filled = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path, flags, &pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard filled > 0 else { return nil }
        let found = Array(pids.prefix(Int(filled) / MemoryLayout<Int32>.size))
        return VaultHolder.name(of: found, own: getpid(), appName: { NSRunningApplication(processIdentifier: $0)?.localizedName }) { pid in
            var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
            func text() -> String { String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self) }
            if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 { return text() }
            return proc_name(pid, &buffer, UInt32(buffer.count)) > 0 ? text() : nil
        }
    }

    // Read-only always hidden, writable when asked (VaultSessionGuard.mount).
    static func mount(_ volume: inout VaultSessionVolume, readOnly: Bool, hidden: Bool = false) async throws(SessionDiskError) {
        try prepareFolder()
        let command: VerifiedDiskCommand
        switch await facts(volume, for: "mount") {
        case .failure(let error): throw error
        case .success(let facts):
            do {
                command = try VaultSessionGuard.mount(
                    volume, at: mountPath, readOnly: readOnly, hidden: hidden, mountPointReady: mountPointReady, info: facts.info,
                    image: facts.image
                )
            } catch {
                throw .refused(error.reason)
            }
        }
        try openMountPoint()
        let mounted = await Diskutil.run(command)
        guard !mounted.stopped, mounted.status == 0 else {
            closeMountPoint()
            throw mounted.stopped ? .stopped(mounted.summary) : .failed(mounted.summary)
        }
        guard case .mounted(let at, let writable) = await state(&volume), samePath(at, mountPath), writable == !readOnly else {
            closeMountPoint()
            throw .failed(String(localized: "The disk is not mounted as asked."))
        }
        linkHome(volume)
        let browsable = isBrowsable(volume)
        if let browsable, browsable == (readOnly || hidden) { log.error("session volume mounted, but its nobrowse flag is not as asked") }
        log.info("session volume mounted \(readOnly ? "read-only" : "writable", privacy: .public)\(browsable == false ? ", hidden" : "", privacy: .public)")
    }

    // Without force, the volume is unmounted first, by the app's own unmount, so that diskutil only
    // detaches an unmounted image; DiskArbitration still asks the apps registered for it to approve the
    // eject.
    static func eject(_ volume: VaultSessionVolume, force: Bool) async -> EjectOutcome {
        if !force {
            switch await unmount(volume, force: false) {
            case .unmounted: break
            case .busy(let process): return .busy("the volume is in use\(process.map { " by \($0)" } ?? "")")
            case .failed(let reason): return .busy(reason)
            case .unverified(let reason):
                // Unmounted by someone else between diskutil's answer and the descriptor opened there:
                // nothing is left to unmount, and the eject's own check follows.
                await awaitUnmounted(volume)
                var current = volume
                guard await state(&current) == .unmounted else { return .unverified(reason) }
            case .stopped(let reason): return .stopped(reason)
            }
        }
        let command: VerifiedDiskCommand
        switch await facts(volume, for: "eject") {
        case .failure(.stopped(let reason)): return .stopped(reason)
        case .failure(let error): return .unverified(error.message)
        case .success(let facts):
            do {
                command = try VaultSessionGuard.eject(volume, force: force, info: facts.info, image: facts.image)
            } catch {
                return .unverified(error.reason)
            }
        }
        let result = await Diskutil.run(command)
        guard let image = image() else { return .unverified(String(localized: "the list of attached disk images could not be read")) }
        if image == .detached {
            log.info("session image ejected")
            closeMountPoint()
            return .ejected
        }
        log.info("session image eject refused: \(result.summary, privacy: .public)")
        return result.stopped ? .stopped(result.summary) : .busy(result.summary)
    }

    // For a session whose content is saved or worth nothing: ejected, by force if need be, and deleted.
    // An image that is detached already only has its files deleted.
    static func remove(_ volume: VaultSessionVolume?) async -> Bool {
        switch image() {
        case nil, .foreign?:
            return false
        case .detached?:
            return deleteFiles()
        case .attached?:
            var found = volume
            if found == nil { found = await discover() }
            guard let known = found else { return false }
            var outcome = await eject(known, force: false)
            if case .busy = outcome { outcome = await eject(known, force: true) }
            guard outcome == .ejected else { return false }
            return deleteFiles()
        }
    }

    static func samePath(_ a: String, _ b: String) -> Bool {
        canonical(a).trimmingCharacters(in: ["/"]) == canonical(b).trimmingCharacters(in: ["/"])
    }

    // MARK: The mounted volume

    // The mount point as a descriptor, only while the session's volume is mounted there; what the app
    // writes into the volume or reads from it goes through it.
    static func openMount(_ volume: VaultSessionVolume) throws(VaultDirectoryError) -> VaultDirectory {
        let resolved = canonical(mountPath)
        return try VaultDirectory.open(mountPath) { VaultSessionGuard.isSessionMount($0, of: volume, at: resolved) }
    }

    static func isMounted(_ volume: VaultSessionVolume) -> Bool {
        (try? openMount(volume)) != nil
    }

    // Of the volume mounted at the mount point: shown by Finder (no nobrowse); nil while not mounted there.
    static func isBrowsable(_ volume: VaultSessionVolume) -> Bool? {
        (try? openMount(volume))?.isBrowsable
    }

    // Mounted writable at the mount point and shown by Finder: only a session of this run, and only
    // while no lock has it read-only.
    static func isShown(_ volume: VaultSessionVolume) -> Bool {
        guard linkAllowed.withLock({ $0 }), let root = try? openMount(volume) else { return false }
        return root.isBrowsable == true && root.isWritable == true
    }

    // Before anything is extracted. The marker keeps Spotlight out, so an unlock that cannot make it
    // stops; mdutil -i off creates .Spotlight-V100 and may need root, so it runs only where -s reports
    // indexing on. mdutil takes a path, so the mount is checked again right before each run.
    static func keepSpotlightOut(_ volume: VaultSessionVolume, root: VaultDirectory) async throws(VaultDirectoryError) -> SpotlightCheck {
        try root.createEmptyFile(".metadata_never_index")
        func state() async throws(VaultDirectoryError) -> SpotlightCheck {
            _ = try openMount(volume)
            let status = await Tool.mdutil(["-s", mountPath])
            if !status.stopped, status.status != 0 { log.error("session volume: mdutil -s did not end well (\(status.status))") }
            let summary = status.summary.isEmpty ? "mdutil -s: \(status.status)" : status.summary
            return SpotlightCheck.read(exit: status.status, stopped: status.stopped, output: status.text, summary: summary)
        }
        let before = try await state()
        guard before == .indexing else { return before }
        _ = try openMount(volume)
        let off = await Tool.mdutil(["-i", "off", mountPath])
        if off.stopped { return .unchecked(off.summary) }
        let after = try await state()
        if after == .indexing { log.error("session volume: Spotlight reports indexing enabled") }
        return after
    }

    static func clearQuickLookCache() async {
        let result = await Tool.qlmanage(["-r", "cache"])
        if result.status != 0 { log.info("qlmanage -r cache failed (\(result.status))") }
    }
}
