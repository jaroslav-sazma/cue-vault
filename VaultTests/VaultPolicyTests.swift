import Darwin
import Foundation
import Testing

private let now = Date(timeIntervalSince1970: 1_800_000_000)

@Suite("Vault lock target")
struct VaultLockTargetTests {
    private let file = URL(filePath: "/Users/user/Google Drive/My Drive/trezor.cuevault")
    private let mark = VaultFileMark(size: 1_000, header: Data(repeating: 7, count: VaultContainer.headerSize))

    @Test("the vault file is replaced only against the mark of the unlock, beside it without one, aside when it is gone")
    func decide() {
        #expect(VaultLockTarget.decide(file: file, unlockMark: mark) == .replace(file, expected: mark))
        #expect(VaultLockTarget.decide(file: file, unlockMark: nil) == .conflict(file))
        #expect(VaultLockTarget.decide(file: nil, unlockMark: mark) == .aside)
        #expect(VaultLockTarget.decide(file: nil, unlockMark: nil) == .aside)
    }
}

@Suite("Vault replacement check")
struct VaultFileMarkTests {
    private static let password = "replacement-check-password"

    @Test("the file there is the one decided on only with the same length and header")
    func matches() throws {
        let writer = VaultWriter(iterations: 100_000)
        let created = try writer.create(password: Self.password, to: MemoryOutput())
        let first = MemoryOutput()
        let saved = try writer.save(over: created.header, key: created.key, to: first) { try writeArchive([fileEntry("a", "one")], to: $0) }
        let again = MemoryOutput()
        _ = try writer.save(over: saved.header, key: saved.key, to: again) { try writeArchive([fileEntry("a", "one")], to: $0) }
        let decided = try VaultFileMark(MemoryInput(first.data))
        #expect(decided.size == first.data.count)
        #expect(decided.header == saved.header.bytes)
        #expect(try VaultFileMark(MemoryInput(first.data)) == decided)
        // The same content written again has the same length, but a new nonce_prefix.
        #expect(again.data.count == first.data.count)
        #expect(try VaultFileMark(MemoryInput(again.data)) != decided)
        #expect(VaultFileMark(size: decided.size + 1, header: decided.header) != decided)
    }

    @Test("a file shorter than a header is marked by what it has")
    func short() throws {
        let mark = try VaultFileMark(MemoryInput(Data("CUEVAULT".utf8)))
        #expect(mark == VaultFileMark(size: 8, header: Data("CUEVAULT".utf8)))
    }
}

@Suite("Vault snapshot")
struct VaultSnapshotTests {
    private static func scan(_ items: [(VaultEntry, Int)]) -> VaultScan {
        VaultScan(entries: items.map(\.0), nanoseconds: items.map(\.1), foreignDotUnderscore: [])
    }

    private let items: [(VaultEntry, Int)] = [
        (VaultEntry(path: "docs/", isDirectory: true, mtime: 100), 5),
        (VaultEntry(path: "docs/cert.pem", isDirectory: false, mtime: 200, size: 3), 0),
        (VaultEntry(path: "a.txt", isDirectory: false, mtime: 300, size: 1), 0),
    ]

    @Test("order and folder times do not count")
    func ignoresOrderAndFolderTimes() {
        var touched = Array(items.reversed())
        touched[touched.firstIndex { $0.0.isDirectory }!].0.mtime = 999
        touched[touched.firstIndex { $0.0.isDirectory }!].1 = 123
        #expect(VaultSnapshot(Self.scan(touched)) == VaultSnapshot(Self.scan(items)))
    }

    @Test("a file's size, seconds, nanoseconds or path, a new or removed entry and a kind change each count")
    func countsEachChange() {
        let base = VaultSnapshot(Self.scan(items))
        var size = items
        size[1].0.size = 4
        var seconds = items
        seconds[2].0.mtime = 301
        var nanoseconds = items
        nanoseconds[2].1 = 1
        var renamed = items
        renamed[2].0.path = "b.txt"
        let added = items + [(VaultEntry(path: "empty/", isDirectory: true, mtime: 1), 0)]
        let removed = Array(items.dropLast())
        let kind = [(VaultEntry(path: "item", isDirectory: false, mtime: 5), 0)]
        for variant in [size, seconds, nanoseconds, renamed, added, removed] {
            #expect(VaultSnapshot(Self.scan(variant)) != base)
        }
        #expect(VaultSnapshot(Self.scan(kind)) != VaultSnapshot(Self.scan([(VaultEntry(path: "item/", isDirectory: true, mtime: 5), 0)])))
    }

    @Test("an NFD path counts as its NFC twin, as the archive writer stores it")
    func normalizesPaths() {
        let nfc = [(VaultEntry(path: "\u{010D}.txt", isDirectory: false, mtime: 1, size: 1), 0)]
        let nfd = [(VaultEntry(path: "c\u{030C}.txt", isDirectory: false, mtime: 1, size: 1), 0)]
        #expect(VaultSnapshot(Self.scan(nfc)) == VaultSnapshot(Self.scan(nfd)))
    }

    @Test("junk and \"._\" files are not in the scan, so they never count; a foreign one is named")
    func junk() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("keep".utf8).write(to: root.appending(path: "keep.txt"))
        let folder = try folderDescriptor(root)
        let before = try lockSnapshot(folder).snapshot
        try Data([0]).write(to: root.appending(path: ".DS_Store"))
        try Data(VaultArchive.appleDoubleMagic + [0, 2]).write(to: root.appending(path: "._keep.txt"))
        try Data().write(to: root.appending(path: ".metadata_never_index"))
        #expect(try lockSnapshot(folder).snapshot == before)
        try Data("mine".utf8).write(to: root.appending(path: "._mine"))
        let read = try lockSnapshot(folder)
        #expect(read.snapshot == before)
        #expect(read.scan.foreignDotUnderscore == ["._mine"])
    }

    @Test("a file moved into the disk's Trash has left the vault: the snapshot counts it as a change")
    func trashedCountsAsChange() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("keep".utf8).write(to: root.appending(path: "keep.txt"))
        try Data("gone".utf8).write(to: root.appending(path: "gone.txt"))
        let folder = try folderDescriptor(root)
        let before = try lockSnapshot(folder).snapshot
        let trashed = root.appending(path: ".Trashes/\(getuid())/gone.txt")
        try FileManager.default.createDirectory(at: trashed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: root.appending(path: "gone.txt"), to: trashed)
        let after = try lockSnapshot(folder)
        #expect(after.snapshot != before)
        #expect(after.scan.entries.map(\.path) == ["keep.txt"])
    }
}

@Suite("Vault extraction")
struct VaultExtractionTests {
    // The archive of `items`, extracted into `root` as an unlock does it.
    private func extract(_ items: [(VaultEntry, Data)], into root: VaultDirectory) throws {
        var parser = VaultArchiveParser(archiveSize: try archive(items).count)
        let sink = VaultExtraction(into: root)
        try parser.feed(try archive(items), into: sink)
        try parser.finish(into: sink)
    }

    @Test("what the unlock extracts reads back to the archive's entries, file times included")
    func roundTrip() throws {
        let items = [
            dirEntry("docs/", mtime: 1_700_000_000),
            fileEntry("docs/cert.pem", "pem", mtime: 1_700_000_100),
            dirEntry("docs/deep/", mtime: 1_700_000_200),
            fileEntry("docs/deep/\u{010D}.txt", "x", mtime: 1_600_000_000),
            dirEntry("empty/", mtime: 1_700_000_300),
            fileEntry("a.txt", "", mtime: 1_700_000_400),
        ]
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try folderDescriptor(root)
        try extract(items, into: folder)
        let (scan, _) = try lockSnapshot(folder)
        #expect(scan.foreignDotUnderscore.isEmpty)
        #expect(Set(scan.entries.map(\.path)) == Set(items.map(\.0.path).map(\.precomposedStringWithCanonicalMapping)))
        #expect(scan.nanoseconds.allSatisfy { $0 == 0 })
        let times = Dictionary(uniqueKeysWithValues: scan.entries.map { ($0.path, $0.mtime) })
        #expect(times["docs/cert.pem"] == 1_700_000_100)
        #expect(times["docs/"] == 1_700_000_000)
        #expect(times["docs/deep/"] == 1_700_000_200)
    }

    @Test("the folder is kept only once the check confirms its file system, and nothing is written otherwise")
    func checkedRoot() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.path(percentEncoded: false)
        var seen: VaultMountedFileSystem?
        #expect(throws: VaultDirectoryError.notTheVolume) {
            try VaultDirectory.open(path) { found in
                seen = found
                return false
            }
        }
        let found = try #require(seen)
        let resolved = try #require(realpath(path, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        })
        #expect(found.path == resolved)
        #expect(!found.device.isEmpty && !found.mountPoint.isEmpty && !found.type.isEmpty)
        // A temporary folder is no volume's root.
        #expect(found.path != found.mountPoint)
        #expect(try FileManager.default.contentsOfDirectory(atPath: path).isEmpty)
    }

    @Test("extraction writes through no link and over no existing item, and the scan reads through none")
    func noLinks() throws {
        let root = try temporaryDirectory()
        let elsewhere = try temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: elsewhere)
        }
        let link = root.appending(path: "linked").path(percentEncoded: false)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: elsewhere.path(percentEncoded: false))
        #expect(throws: VaultDirectoryError.self) {
            try VaultDirectory.open(link) { _ in true }
        }
        let folder = try folderDescriptor(root)
        let through: [[(VaultEntry, Data)]] = [
            [dirEntry("linked/", mtime: 1), fileEntry("linked/secret", "x", mtime: 1)],
            [fileEntry("linked", "x", mtime: 1)],
            [dirEntry("linked/", mtime: 1), dirEntry("linked/deeper/", mtime: 1)],
        ]
        for items in through {
            #expect(throws: VaultDirectoryError.self) { try extract(items, into: folder) }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path(percentEncoded: false)).isEmpty)
        try extract([fileEntry("kept", "one", mtime: 1)], into: folder)
        #expect(throws: VaultDirectoryError.self) { try extract([fileEntry("kept", "two", mtime: 1)], into: folder) }
        #expect(try Data(contentsOf: root.appending(path: "kept")) == Data("one".utf8))
        try folder.createEmptyFile(".metadata_never_index")
        #expect(FileManager.default.fileExists(atPath: root.appending(path: ".metadata_never_index").path(percentEncoded: false)))
        try Data("secret".utf8).write(to: elsewhere.appending(path: "file"))
        #expect(throws: VaultDirectoryError.self) { try folder.openFile([Array("linked".utf8), Array("file".utf8)]) }
        #expect(throws: VaultDirectoryError.self) { try folder.list([Array("linked".utf8)]) }
    }

    @Test("junk is left out, and a \"._\" item that is no AppleDouble file is named")
    func junk() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        func put(_ path: String, _ bytes: [UInt8]) throws {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(bytes).write(to: url)
        }
        try put("keep.txt", Array("keep".utf8))
        try put(".DS_Store", [0, 0, 0, 1])
        try put("sub/.DS_Store", [0])
        try put("._keep.txt", VaultArchive.appleDoubleMagic + [0, 2, 0, 0])
        try put("sub/._notes", Array("my notes".utf8))
        try put("._x", [0x00, 0x05])
        try FileManager.default.createDirectory(at: root.appending(path: "._folder"), withIntermediateDirectories: true)
        try put(".Trashes/a", [1])
        let scanned = try VaultArchive.scan(try folderDescriptor(root))
        #expect(Set(scanned.entries.map(\.path)) == ["keep.txt", "sub/"])
        #expect(scanned.foreignDotUnderscore == ["._folder", "._x", "sub/._notes"])
    }
}

@Suite("Vault notices")
struct VaultNoticeTests {
    @Test("a notification never names what is in the vault; the detail does", arguments: [
        VaultNotice.unsupportedItem("Taxes/secret-link"), .unsavableName("Taxes/secret-name", tooLong: true),
        .unsavableName("Taxes/secret-name", tooLong: false), .fileTooLarge("Taxes/secret-backup.dmg"),
        .notSaved(reason: "A file in the vault could not be read.", detail: "Taxes/secret.pdf could not be opened."),
        .foreignDotUnderscore("Taxes/._secret"),
    ])
    func noNames(_ notice: VaultNotice) throws {
        let text = notice.text
        for part in [text.title, text.subtitle, text.body] {
            #expect(!part.contains("Taxes"), "\(notice.kind) names the item")
        }
        #expect(try #require(notice.detail).contains("Taxes"))
    }

    @Test("a busy volume names the program that holds it when diskutil gave it")
    func busy() {
        #expect(VaultNotice.busy(process: "TextEdit").text.subtitle == "TextEdit has a file from the vault open.")
        #expect(VaultNotice.busy(process: nil).text.subtitle == "A file from the vault is open.")
        #expect(VaultNotice.busy(process: nil).text.body.contains("Nothing was written"))
    }

    @Test("a \"._\" item the vault cannot keep stops the save rather than being left out")
    func dotUnderscoreNotSaved() {
        #expect(VaultNotice.foreignDotUnderscore("._notes").text.title == "Vault not saved")
    }

    @Test("changes saved aside say whether the file is gone or could not be written")
    func savedAside() {
        let missing = VaultNotice.savedAside(fileName: "v 20270115T080000Z.cuevault", fileMissing: true).text
        let unwritten = VaultNotice.savedAside(fileName: "v 20270115T080000Z.cuevault", fileMissing: false).text
        #expect(missing.title == "Vault file not found")
        #expect(unwritten.title != missing.title)
        #expect(!unwritten.title.contains("not found") && unwritten.body.contains("v 20270115T080000Z.cuevault"))
        #expect(missing.subtitle.contains("Unsaved"))
        #expect(missing.body.contains(VaultNotice.unsavedFolder) && unwritten.body.contains(VaultNotice.unsavedFolder))
    }

    @Test("a disk the app could not confirm says whether the vault was saved")
    func unverified() {
        let saved = VaultNotice.unverified(saved: true).text
        let unsaved = VaultNotice.unverified(saved: false).text
        #expect(saved.title.contains("saved") && !saved.title.contains("not saved") && saved.body.contains("written"))
        #expect(unsaved.title == "Vault not saved" && unsaved.body.contains("stays unlocked"))
    }

    @Test("every notice has a kind of its own")
    func kinds() {
        let all: [VaultNotice] = [
            .busy(process: nil), .unsupportedItem(""), .unsavableName("", tooLong: true), .foreignDotUnderscore(""),
            .conflict(fileName: ""), .savedAside(fileName: "", fileMissing: true), .notSaved(reason: ""), .readOnly, .sessionLost,
            .lastSessionLost, .leftAlone, .spotlightIndexing, .unlockDiskLeft, .diskLeft, .diskUnavailable(detail: nil), .discardFailed,
            .unverified(saved: true), .stopped(saved: true), .fileTooLarge(""),
        ]
        #expect(Set(all.map(\.kind)).count == all.count)
    }

    @Test("a file too large for the format is told apart from a name the vault cannot keep")
    func fileTooLarge() {
        let notice = VaultNotice.archive(VaultWriteError.fileTooLarge("backup.dmg"))
        #expect(notice == .fileTooLarge("backup.dmg"))
        #expect(notice.text.title == "Vault not saved" && notice.text.subtitle == "It holds a file that is too large.")
        #expect(notice.detail == "The file “backup.dmg” is too large for the vault — a file in it must be smaller than 8 GiB.")
        #expect(VaultNotice.archive(VaultWriteError.invalidPath("a/../b")) == .unsavableName("a/../b", tooLong: false))
        #expect(VaultNotice.archive(VaultWriteError.pathTooLong("long")) == .unsavableName("long", tooLong: true))
        #expect(VaultNotice.archive(VaultWriteError.unsupportedItem("link")) == .unsupportedItem("link"))
    }

    @Test("a disk not available keeps the vault and its changes, never says they are lost")
    func diskUnavailable() {
        let text = VaultNotice.diskUnavailable(detail: nil).text
        #expect(text.title == "Vault still unlocked" && !text.body.contains("lost") && text.body.contains("retry"))
        #expect(text.body.contains("Close Without Saving"))
        #expect(VaultNotice.diskUnavailable(detail: "attach failed").detail == "attach failed")
        #expect(VaultNotice.diskUnavailable(detail: "attach failed").text == text)
        #expect(VaultNotice.discardFailed.text.body.contains("stays unlocked"))
        #expect(VaultNotice.diskLeft.text.body.contains("read-only"))
    }
}

@Suite("Vault file names")
struct VaultFileNameTests {
    @Test("a conflict copy never takes a name already beside the vault")
    func conflictNames() {
        #expect(VaultFileNames.conflict(base: "trezor", taken: []) == "trezor.conflict.cuevault")
        let taken: Set = ["trezor.conflict.cuevault", "trezor.conflict 2.cuevault"]
        #expect(VaultFileNames.conflict(base: "trezor", taken: taken) == "trezor.conflict 3.cuevault")
    }

    @Test("an unsaved copy is named by the vault and the UTC time, and never takes a name already there")
    func unsavedName() {
        #expect(VaultFileNames.unsaved(base: "trezor", at: now, taken: []) == "trezor 20270115T080000Z.cuevault")
        let taken: Set = ["trezor 20270115T080000Z.cuevault"]
        #expect(VaultFileNames.unsaved(base: "trezor", at: now, taken: taken) == "trezor 20270115T080000Z 2.cuevault")
        #expect(VaultFileNames.stamp(Date(timeIntervalSince1970: 1_800_000_000.9)) == "20270115T080000Z")
    }
}
