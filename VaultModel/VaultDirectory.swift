import Darwin
import Foundation

nonisolated struct VaultMountedFileSystem: Equatable, Sendable {
    // f_mntfromname, f_mntonname and f_fstypename of fstatfs.
    var device: String
    var mountPoint: String
    var type: String
    // ATTR_VOL_UUID; nil when the file system reports none.
    var volumeUUID: String?
    // F_GETPATH of the descriptor.
    var path: String
}

nonisolated enum VaultDirectoryError: Error, Equatable, Sendable {
    // The folder opened is not on the volume asked for: the volume is not mounted there.
    case notTheVolume
    case system(Int32, String)

    var message: String {
        switch self {
        case .notTheVolume: String(localized: "The vault's disk is not mounted where it should be.")
        case .system(let code, let what): "\(what): \(String(cString: strerror(code)))"
        }
    }
}

// A descriptor of the folder a volume is mounted on, opened without following a link and kept only
// once `accept` confirms the file system it is on. What is written or read through it is on that
// file system or nowhere: should the volume be unmounted by force meanwhile, a write or a read fails
// rather than reaching the empty folder on the disk beneath, and while it is open an unmount without
// force is refused, so it is closed before the app's own.
nonisolated final class VaultDirectory: @unchecked Sendable {
    private let descriptor: Int32

    private init(_ descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }

    static func open(_ path: String, accept: (VaultMountedFileSystem) -> Bool) throws(VaultDirectoryError) -> VaultDirectory {
        let descriptor = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw .system(errno, String(localized: "The vault's folder could not be opened")) }
        let directory = VaultDirectory(descriptor)
        guard let found = directory.fileSystem(), accept(found) else { throw .notTheVolume }
        return directory
    }

    private func fileSystem() -> VaultMountedFileSystem? {
        var info = statfs()
        guard fstatfs(descriptor, &info) == 0 else { return nil }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &path) == 0 else { return nil }
        func text<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        return VaultMountedFileSystem(
            device: text(info.f_mntfromname), mountPoint: text(info.f_mntonname), type: text(info.f_fstypename),
            volumeUUID: volumeUUID(), path: String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        )
    }

    private func volumeUUID() -> String? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_UUID)
        var buffer = [UInt8](repeating: 0, count: 4 + MemoryLayout<uuid_t>.size)
        guard fgetattrlist(descriptor, &request, &buffer, buffer.count, 0) == 0 else { return nil }
        let uuid = buffer.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(fromByteOffset: 4, as: uuid_t.self)) }
        return uuid == UUID(uuid: UUID_NULL) ? nil : uuid.uuidString
    }

    // Whether its file system is mounted without nobrowse (MNT_DONTBROWSE clear); nil when unknown.
    var isBrowsable: Bool? {
        var info = statfs()
        guard fstatfs(descriptor, &info) == 0 else { return nil }
        return info.f_flags & UInt32(MNT_DONTBROWSE) == 0
    }

    // MNT_RDONLY clear; nil when unknown.
    var isWritable: Bool? {
        var info = statfs()
        guard fstatfs(descriptor, &info) == 0 else { return nil }
        return info.f_flags & UInt32(MNT_RDONLY) == 0
    }

    func createEmptyFile(_ name: String) throws(VaultDirectoryError) {
        let file = openat(descriptor, name, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard file >= 0 else { throw .system(errno, String(localized: "\(name) could not be created")) }
        close(file)
    }

    // The caller closes the descriptor.
    func folder(_ components: [[UInt8]], creating: Bool) throws(VaultDirectoryError) -> Int32 {
        var current = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard current >= 0 else { throw .system(errno, String(localized: "The vault's folder could not be opened")) }
        for component in components {
            let name = cString(component)
            let made = creating ? name.withUnsafeBufferPointer { mkdirat(current, $0.baseAddress!, 0o777) } : 0
            let code = errno
            guard made == 0 || code == EEXIST else {
                close(current)
                throw .system(code, String(localized: "A folder could not be created"))
            }
            let next = name.withUnsafeBufferPointer { openat(current, $0.baseAddress!, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
            let opened = errno
            close(current)
            guard next >= 0 else { throw .system(opened, String(localized: "A folder could not be opened")) }
            current = next
        }
        return current
    }

    static func create(named name: [UInt8], in folder: Int32) throws(VaultDirectoryError) -> VaultDescriptor {
        let file = cString(name).withUnsafeBufferPointer {
            openat(folder, $0.baseAddress!, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o666)
        }
        guard file >= 0 else { throw .system(errno, String(localized: "A file could not be created")) }
        return try described(file)
    }

    // A regular file below the folder, for reading. O_NONBLOCK keeps a FIFO put there from holding
    // the open; it changes nothing for a regular file.
    func openFile(_ components: [[UInt8]]) throws(VaultDirectoryError) -> VaultDescriptor {
        guard let name = components.last else { throw .system(EISDIR, String(localized: "A file could not be opened")) }
        let parent = try folder(Array(components.dropLast()), creating: false)
        defer { close(parent) }
        let file = cString(name).withUnsafeBufferPointer {
            openat(parent, $0.baseAddress!, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard file >= 0 else { throw .system(errno, String(localized: "A file could not be opened")) }
        let opened = try Self.described(file)
        guard opened.type == S_IFREG else { throw .system(EFTYPE, String(localized: "A file could not be opened")) }
        return opened
    }

    struct Listed: Sendable {
        var name: [UInt8]
        // The S_IFMT bits of st_mode, of the item itself, not of what a link points to.
        var type: mode_t
        // Whole seconds, clamped to what the archive holds, and the nanoseconds beyond them.
        var mtime: Int
        var nanoseconds: Int
        var size: Int
    }

    func list(_ components: [[UInt8]]) throws(VaultDirectoryError) -> [Listed] {
        let opened = try folder(components, creating: false)
        guard let stream = fdopendir(opened) else {
            let code = errno
            close(opened)
            throw .system(code, String(localized: "A folder could not be read"))
        }
        defer { closedir(stream) }
        var found: [Listed] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw .system(errno, String(localized: "A folder could not be read")) }
                return found
            }
            let name = withUnsafeBytes(of: entry.pointee.d_name) { Array($0.prefix(Int(entry.pointee.d_namlen))) }
            if name == [UInt8(ascii: ".")] || name == [UInt8(ascii: "."), UInt8(ascii: ".")] { continue }
            var info = stat()
            guard cString(name).withUnsafeBufferPointer({ fstatat(dirfd(stream), $0.baseAddress!, &info, AT_SYMLINK_NOFOLLOW) }) == 0
            else { throw .system(errno, String(localized: "An item could not be read")) }
            let seconds = min(max(Int(info.st_mtimespec.tv_sec), 0), VaultArchive.maxMtime)
            found.append(Listed(
                name: name, type: info.st_mode & S_IFMT, mtime: seconds, nanoseconds: Int(info.st_mtimespec.tv_nsec),
                size: Int(info.st_size)
            ))
        }
    }

    private static func described(_ file: Int32) throws(VaultDirectoryError) -> VaultDescriptor {
        do {
            return try VaultDescriptor(owning: file)
        } catch {
            guard case .system(let code, let what) = error else { throw .system(EIO, String(localized: "A file could not be read")) }
            throw .system(code, what)
        }
    }

    static func setModificationTime(_ descriptor: Int32, _ mtime: Int) throws(VaultDirectoryError) {
        let times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), timespec(tv_sec: mtime, tv_nsec: 0)]
        guard futimens(descriptor, times) == 0 else { throw .system(errno, String(localized: "A modification time could not be set")) }
    }
}

private nonisolated func cString(_ bytes: [UInt8]) -> [CChar] {
    bytes.map { CChar(bitPattern: $0) } + [0]
}
