import Darwin
import Foundation
import os

nonisolated struct VaultSettings: Sendable {
    var bookmark: Data
    var path: String
    var vaultID: Data

    private static let bookmarkKey = "vaultBookmark"
    private static let pathKey = "vaultPath"
    private static let vaultIDKey = "vaultID"
    private static let openInFinderKey = "vaultOpenInFinder"
    private static let forceAutoLockKey = "vaultForceAutoLock"

    var fileURL: URL { URL(filePath: path) }

    static func load() -> VaultSettings? {
        let defaults = UserDefaults.standard
        guard let bookmark = defaults.data(forKey: bookmarkKey), let path = defaults.string(forKey: pathKey),
              let hex = defaults.string(forKey: vaultIDKey), let vaultID = Data(hex: hex), vaultID.count == 16
        else { return nil }
        return VaultSettings(bookmark: bookmark, path: path, vaultID: vaultID)
    }

    func save() {
        let defaults = UserDefaults.standard
        defaults.set(bookmark, forKey: Self.bookmarkKey)
        defaults.set(path, forKey: Self.pathKey)
        defaults.set(vaultID.hex, forKey: Self.vaultIDKey)
    }

    static func forget() {
        for key in [bookmarkKey, pathKey, vaultIDKey] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    static var openInFinder: Bool {
        get { UserDefaults.standard.object(forKey: openInFinderKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: openInFinderKey) }
    }

    static var forceAutoLock: Bool {
        get { UserDefaults.standard.bool(forKey: forceAutoLockKey) }
        set { UserDefaults.standard.set(newValue, forKey: forceAutoLockKey) }
    }
}

nonisolated enum VaultFileResolution: Equatable, Sendable {
    case found(URL, bookmark: Data?)
    case missing
    // In the session folder, which holds the vault's disk and its mount point.
    case misplaced(URL)

    var url: URL? {
        if case .found(let url, _) = self { url } else { nil }
    }
}

nonisolated struct VaultFileLookup: Sendable {
    var resolution: VaultFileResolution
    // Only for a file missing whose place is away.
    var placeAway: VaultFilePlace?
}

nonisolated enum VaultIOError: Error, Sendable {
    case notFound
    // Under the replacement's coordinated write, the file there was not the one decided on.
    case changedOnDisk
    case read(String)
    case write(String)
    // A new vault refused for permission in a File Provider folder, as the root of a Google Drive account.
    case notWritable(googleDrive: Bool)
}

nonisolated enum VaultFiles {
    private static let log = Logger(subsystem: "app.cue.vault", category: "vault")

    // Where a vault file never lives: the session folder, which holds the vault's disk and the
    // folder it opens in, which a lock ejects or an unlock covers.
    static func isForbidden(_ url: URL) -> Bool {
        isInside(url, SessionDisk.folder)
    }

    static func isInside(_ url: URL, _ folder: URL) -> Bool {
        func path(_ url: URL) -> String {
            url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false).trimmingCharacters(in: ["/"])
        }
        let folder = path(folder)
        let candidate = path(url)
        return candidate == folder || candidate.hasPrefix(folder + "/")
    }

    static func bookmark(for url: URL) throws(VaultIOError) -> Data {
        do {
            return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            throw .read(error.localizedDescription)
        }
    }

    // The bookmark follows a rename or a move on the volume; the path is the fallback. A file that
    // went to the Trash counts as gone, and so does one moved where a vault file never lives. A
    // refreshed bookmark comes back when the stored one is stale.
    static func resolve(_ settings: VaultSettings) -> VaultFileResolution {
        var stale = false
        var misplaced: VaultFileResolution?
        if let url = try? URL(
            resolvingBookmarkData: settings.bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil,
            bookmarkDataIsStale: &stale
        ), !isInTrash(url), FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            if isForbidden(url) {
                misplaced = .misplaced(url)
            } else {
                return .found(url, bookmark: stale ? try? bookmark(for: url) : nil)
            }
        }
        let fallback = settings.fileURL
        guard FileManager.default.fileExists(atPath: fallback.path(percentEncoded: false)), !isForbidden(fallback)
        else { return misplaced ?? .missing }
        log.info("vault bookmark did not resolve, the stored path did")
        return .found(fallback, bookmark: try? bookmark(for: fallback))
    }

    // Free of any state, so it may run off the engine's queue on a copy of the settings.
    static func check(_ settings: VaultSettings) -> VaultFileLookup {
        let resolution = resolve(settings)
        return VaultFileLookup(resolution: resolution, placeAway: resolution == .missing ? awayPlace(of: settings.path) : nil)
    }

    // For a file not found: its place's root, when that is missing, empty or unreadable.
    static func awayPlace(of path: String) -> VaultFilePlace? {
        guard let place = place(of: path) else { return nil }
        let entries = try? FileManager.default.contentsOfDirectory(atPath: place.root)
        return VaultFilePlace.isAway(entries: entries) ? place : nil
    }

    static func place(of path: String) -> VaultFilePlace? {
        VaultFilePlace.of(path, home: FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false))
    }

    private static func isInTrash(_ url: URL) -> Bool {
        guard let trash = try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: url, create: false)
        else { return false }
        return url.standardizedFileURL.path(percentEncoded: false).hasPrefix(trash.standardizedFileURL.path(percentEncoded: false))
    }

    // A coordinated read also has File Provider (Google Drive) download a placeholder first. The
    // descriptor then reads the file as it was opened however long it is kept: a replacement under
    // its name leaves it on the old file.
    static func open(_ url: URL) throws(VaultIOError) -> VaultDescriptor {
        try checkRegular(url)
        var coordination: NSError?
        var result: Result<VaultDescriptor, VaultIOError> = .failure(.notFound)
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordination) { actual in
            do throws(VaultIOError) {
                result = .success(try openChecked(actual))
            } catch {
                result = .failure(error)
            }
        }
        if let coordination { throw .read(coordination.localizedDescription) }
        return try result.get()
    }

    private static func openChecked(_ url: URL) throws(VaultIOError) -> VaultDescriptor {
        let descriptor = Darwin.open(url.path(percentEncoded: false), O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            let code = errno
            throw code == ENOENT ? .notFound : .read(String(cString: strerror(code)))
        }
        let file: VaultDescriptor
        do {
            file = try VaultDescriptor(owning: descriptor)
        } catch {
            throw .read(error.message)
        }
        guard file.type == S_IFREG else { throw .notFound }
        return file
    }

    private static func checkRegular(_ url: URL) throws(VaultIOError) {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { throw .notFound }
    }

    // What macOS would let an important write use on the volume of `url`, or of its nearest folder that
    // exists.
    static func freeSpace(near url: URL) -> Int? {
        var place = url
        while !FileManager.default.fileExists(atPath: place.path(percentEncoded: false)), place.pathComponents.count > 1 {
            place = place.deletingLastPathComponent()
        }
        let values = try? place.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacityForImportantUsage.map(Int.init) ?? values?.volumeAvailableCapacity
    }

    // The new content is staged in the system's replacement directory for the file's volume, then
    // swapped in under a coordinated write, so File Provider sees a change of the same file rather
    // than a new one, and only while the file there is still `expected`, the one the decision was
    // made on: Google Drive may have put another version in its place since. A swap that fails may
    // leave the staged file where it was.
    static func replace(_ url: URL, with staged: VaultStaged, expected: VaultFileMark) throws(VaultIOError) {
        var coordination: NSError?
        var failure: VaultIOError?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordination) { actual in
            guard mark(of: actual) == expected else {
                failure = .changedOnDisk
                return
            }
            do {
                let placed = try FileManager.default.replaceItemAt(actual, withItemAt: staged.url)
                flushInPlace(placed ?? actual)
            } catch {
                failure = writeFailure(error, at: actual, writing: .replacement)
            }
        }
        if let coordination { throw writeFailure(coordination, at: url, writing: .replacement) }
        if let failure {
            if case .changedOnDisk = failure { log.info("vault file changed on disk before its replacement") }
            throw failure
        }
    }

    // Read under the coordinated write, which downloads nothing: a placeholder that would have to be
    // downloaded first is never read there (it would wait for File Provider inside the coordination)
    // and counts as another file.
    private static func mark(of url: URL) -> VaultFileMark? {
        inPlace(url) { try? VaultFileMark($0) }
    }

    // The file where it lies, opened and used with the materialization of dataless files off.
    private static func inPlace<T>(_ url: URL, _ body: (VaultDescriptor) -> T?) -> T? {
        let previous = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { if previous >= 0 { _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, previous) } }
        let descriptor = Darwin.open(url.path(percentEncoded: false), O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0, let file = try? VaultDescriptor(owning: descriptor), file.type == S_IFREG else { return nil }
        return body(file)
    }

    // Once a staged file is where it stays. Its content went to the disk before the move, the move
    // itself has not: a lock deletes the session's image next, and a power cut before the drive has
    // the new name would bring the old file back with nothing left of the session. Only logged when
    // it fails, as the file is in place by then.
    private static func flushInPlace(_ url: URL) {
        guard let flush = inPlace(url, { $0.sync() }) else {
            log.error("vault file in place could not be opened to be flushed")
            return
        }
        noteFallback(flush)
        if flush.code != 0 { log.error("vault file in place not flushed: \(String(cString: strerror(flush.code)), privacy: .public)") }
    }

    // fsync leaves what the drive holds in its cache to the drive.
    static func noteFallback(_ flush: VaultFlush) {
        guard flush.refused != 0 else { return }
        log.info("F_FULLFSYNC refused, fsync asked instead: \(String(cString: strerror(flush.refused)), privacy: .public)")
    }

    // A new file never overwrites one already there.
    static func create(_ url: URL, with staged: VaultStaged, writing: VaultDriveFolder.Write) throws(VaultIOError) {
        var coordination: NSError?
        var failure: VaultIOError?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: [], error: &coordination) { actual in
            do {
                try FileManager.default.moveItem(at: staged.url, to: actual)
                flushInPlace(actual)
            } catch {
                failure = writeFailure(error, at: actual, writing: writing)
            }
        }
        if let coordination { throw writeFailure(coordination, at: url, writing: writing) }
        if let failure { throw failure }
    }

    // The root of a Google Drive account takes no files.
    static func acceptsNewFiles(_ folder: URL) -> Bool {
        access(folder.path(percentEncoded: false), W_OK) == 0
    }

    // Nil when a new vault file can go into the folder.
    static func refusal(of folder: URL) -> VaultFailure? {
        let path = folder.standardizedFileURL.path(percentEncoded: false)
        guard access(path, W_OK) != 0 else { return nil }
        let code = errno
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        guard let refusal = VaultDriveFolder.refusal(accessErrno: code, path: path, home: home) else { return nil }
        log.info("folder takes no new files: \(String(cString: strerror(code)), privacy: .public)")
        return .folderNotWritable(googleDrive: refusal.googleDrive)
    }

    private static func writeFailure(_ error: any Error, at url: URL, writing: VaultDriveFolder.Write) -> VaultIOError {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let path = url.standardizedFileURL.path(percentEncoded: false)
        guard let refusal = VaultDriveFolder.refusal(after: error as NSError, writing: writing, path: path, home: home) else {
            return .write(error.localizedDescription)
        }
        log.error("new vault file refused: \(String(describing: error), privacy: .public)")
        return .notWritable(googleDrive: refusal.googleDrive)
    }

    static func stage(for url: URL) throws(VaultIOError) -> VaultStaged {
        let directory: URL
        do {
            directory = try FileManager.default.url(
                for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true
            )
        } catch {
            throw .write(error.localizedDescription)
        }
        let staging = directory.appending(path: url.lastPathComponent)
        let descriptor = Darwin.open(staging.path(percentEncoded: false), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: directory)
            throw .write(String(cString: strerror(code)))
        }
        do {
            return VaultStaged(directory: directory, url: staging, output: try VaultDescriptor(owning: descriptor))
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw .write(error.message)
        }
    }

    // For changes the vault file cannot take: staged beside the Unsaved folder, on its volume.
    static func stageAside() throws(VaultIOError) -> VaultStaged {
        try makeUnsaved()
        return try stage(for: VaultPlaces.unsaved.appending(path: "unsaved.\(VaultFileNames.fileExtension)"))
    }

    private static func makeUnsaved() throws(VaultIOError) {
        let folder = VaultPlaces.unsaved
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw .write(error.localizedDescription)
        }
    }

    // The staged file as the seal left it: its length and header, read back from the disk.
    static func isValid(_ staged: VaultStaged, sealed: SealedVault, archiveSize: Int) -> Bool {
        let descriptor = Darwin.open(staged.url.path(percentEncoded: false), O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0, let file = try? VaultDescriptor(owning: descriptor), file.type == S_IFREG,
              let head = try? file.read(at: 0, count: min(file.size, VaultContainer.headerSize))
        else { return false }
        return VaultStagedCheck.isValid(head: head, size: file.size, sealed: sealed.header, archiveSize: archiveSize)
    }

    static func siblingNames(of url: URL) -> Set<String> {
        let names = try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path(percentEncoded: false))
        return Set(names ?? [])
    }

    static func baseName(_ url: URL) -> String {
        url.pathExtension.lowercased() == VaultFileNames.fileExtension
            ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
    }

    static func header(of url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: VaultContainer.headerSize)
    }

    // Into the Unsaved folder, under a name of its own.
    static func saveAside(_ staged: VaultStaged, base: String, now: Date = Date()) throws(VaultIOError) -> URL {
        try makeUnsaved()
        let folder = VaultPlaces.unsaved
        let taken = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [])
        let url = folder.appending(path: VaultFileNames.unsaved(base: base, at: now, taken: taken))
        do {
            try FileManager.default.moveItem(at: staged.url, to: url)
            flushInPlace(url)
            return url
        } catch {
            throw .write(error.localizedDescription)
        }
    }
}

// A file written in the system's replacement directory for where it is to go; once it is dropped,
// that directory goes, with the file unless it was moved away.
nonisolated final class VaultStaged: VaultByteWriter {
    let directory: URL
    let url: URL
    private var output: VaultDescriptor?

    init(directory: URL, url: URL, output: VaultDescriptor) {
        self.directory = directory
        self.url = url
        self.output = output
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    var exists: Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    func write(_ bytes: Data) throws {
        guard let output else { throw VaultStreamError.system(EBADF, String(localized: "The staged file is closed")) }
        try output.write(bytes)
    }

    // On the disk before it replaces anything.
    func finish() throws {
        guard let output else { return }
        defer { self.output = nil }
        let flush = output.sync()
        VaultFiles.noteFallback(flush)
        guard flush.code == 0 else { throw VaultStreamError.system(flush.code, String(localized: "The staged file could not be written")) }
    }
}
