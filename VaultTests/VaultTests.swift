import CryptoKit
import Foundation
import Synchronization
import Testing

private nonisolated func sha256(_ data: Data) -> String {
    Data(SHA256.hash(data: data)).hex
}

private nonisolated func bytes(_ key: SymmetricKey) -> Data {
    key.withUnsafeBytes { Data($0) }
}

private nonisolated func expectedItems(_ inputs: VaultVectorFile.Inputs) -> [(VaultEntry, Data)] {
    inputs.entries.map {
        var item = $0.item
        item.0.path = item.0.path.precomposedStringWithCanonicalMapping
        return item
    }
    .sorted { $0.0.path.utf8.lexicographicallyPrecedes($1.0.path.utf8) }
}

private nonisolated func sealInputs(_ inputs: VaultVectorFile.Inputs) -> VaultSealInputs {
    VaultSealInputs(
        iterations: inputs.iterations, salt: Data(vectorHex: inputs.salt), vaultID: Data(vectorHex: inputs.vaultId),
        keyID: Data(vectorHex: inputs.keyId), writtenAt: inputs.writtenAt,
        cek: SymmetricKey(data: Data(vectorHex: inputs.cek)), wrapNonce: Data(vectorHex: inputs.wrapNonce),
        noncePrefix: Data(vectorHex: inputs.noncePrefix)
    )
}

private nonisolated func storedKey(_ inputs: VaultVectorFile.Inputs) -> VaultKey {
    VaultKey(keyID: Data(vectorHex: inputs.keyId), cek: SymmetricKey(data: Data(vectorHex: inputs.cek)))
}

private nonisolated func positive(_ name: String) throws -> VaultVectorFile.Positive {
    try #require(Vectors.vault?.positive.first { $0.name == name })
}

private nonisolated func input(_ name: String) throws -> MemoryInput {
    MemoryInput(try Vectors.vaultFile(name))
}

// Hands out the given values in order, each checked against the size asked for.
private nonisolated final class ScriptedRandom: Sendable {
    private let values: Mutex<[Data]>

    init(_ values: [Data]) {
        self.values = Mutex(values)
    }

    func next(_ count: Int) -> Data {
        values.withLock { values in
            precondition(values.first?.count == count, "the writer drew \(count) bytes out of the scripted order")
            return values.removeFirst()
        }
    }

    var isExhausted: Bool { values.withLock { $0.isEmpty } }
}

private nonisolated func fixedClock(_ seconds: UInt64) -> @Sendable () -> Date {
    { Date(timeIntervalSince1970: TimeInterval(seconds)) }
}

@Suite("fixtures/vault")
struct VaultVectorTests {
    // PBKDF2 at 100 000 iterations is the slow part, so each positive case derives its KEK once.
    static let keks: [String: SymmetricKey] = Dictionary(uniqueKeysWithValues: (Vectors.vault?.positive ?? []).map {
        let inputs = $0.inputs
        return ($0.name, VaultContainer.kek(
            password: inputs.password, salt: Data(vectorHex: inputs.salt), iterations: inputs.iterations
        ))
    })

    @Test(arguments: Vectors.vault?.passwords ?? [])
    func password(_ vector: VaultVectorFile.Password) {
        #expect(VaultPassword.canonicalBytes(vector.input).hex == vector.expected)
    }

    @Test(arguments: Vectors.vault?.positive ?? [])
    func writerReproducesTheFile(_ vector: VaultVectorFile.Positive) throws {
        let kek = try #require(Self.keks[vector.name])
        #expect(bytes(kek).hex == vector.expected.kek)
        let items = vector.inputs.entries.map(\.item)
        let archive = try archive(items)
        #expect(archive.count == vector.expected.archiveSize)
        #expect(sha256(archive) == vector.expected.archiveSha256)
        #expect(try VaultArchive.plan(items.map(\.0)).size == vector.expected.archiveSize)

        let output = MemoryOutput()
        let sealed = try VaultContainer.seal(kek: kek, inputs: sealInputs(vector.inputs), to: output) {
            try writeArchive(items, to: $0)
        }
        let file = output.data
        #expect(file.prefix(VaultContainer.headerSize).hex == vector.expected.header)
        #expect(file.count == vector.expected.size)
        #expect(sealed.size == vector.expected.size)
        #expect(sha256(file) == vector.expected.sha256)
        #expect(sealed.containerHash.hex == vector.expected.sha256)
        #expect(file == (try Vectors.vaultFile(vector.expected.file)))
        #expect(output.largestWrite <= VaultContainer.sealedSegmentSize)
        let header = try VaultHeader.parse(MemoryInput(file)).header
        #expect(header.bytes == file.prefix(VaultContainer.headerSize))
        #expect(sealed.header == header)
        #expect((archive.count + VaultContainer.segmentSize - 1) / VaultContainer.segmentSize == vector.expected.segments)
    }

    @Test(arguments: Vectors.vault?.positive ?? [])
    func readerOpensWithPasswordAndStoredKey(_ vector: VaultVectorFile.Positive) throws {
        let file = try input(vector.expected.file)
        let want = expectedItems(vector.inputs)

        let byPassword = try VaultContainer.open(file, password: vector.inputs.password)
        #expect(byPassword.containerHash.hex == vector.expected.sha256)
        #expect(byPassword.archiveSize == vector.expected.archiveSize)
        #expect(byPassword.key.keyID.hex == vector.inputs.keyId)
        #expect(bytes(byPassword.key.cek).hex == vector.inputs.cek)
        #expect(byPassword.header.vaultID.hex == vector.inputs.vaultId)
        #expect(byPassword.header.writtenAt == vector.inputs.writtenAt)
        let sink = try unpacked(file, byPassword)
        #expect(sink.entries == want.map(\.0))
        #expect(sink.contents == want.map(\.1))
        #expect(sha256(try plaintext(file, byPassword)) == vector.expected.archiveSha256)
        #expect(file.largestRead <= VaultContainer.sealedSegmentSize)

        let byKey = try VaultContainer.open(file, key: storedKey(vector.inputs))
        #expect(byKey.containerHash == byPassword.containerHash)
        #expect(try unpacked(file, byKey).entries == want.map(\.0))
        #expect(VaultContainer.opens(file, header: byKey.header, key: byKey.key))
    }

    @Test(arguments: Vectors.vault?.negative ?? [])
    func readerFailsWithTheCategory(_ vector: VaultVectorFile.Negative) throws {
        let file = try input(vector.expected.file)
        #expect(sha256(file.data) == vector.expected.sha256)
        let expected = try #require(VaultError(rawValue: vector.expected.error))
        if let password = vector.credential.password {
            #expect(throws: expected) { try VaultContainer.open(file, password: password) }
        } else {
            let stored = try #require(vector.credential.storedKey)
            let key = VaultKey(keyID: Data(vectorHex: stored.keyId), cek: SymmetricKey(data: Data(vectorHex: stored.cek)))
            #expect(throws: expected) { try VaultContainer.open(file, key: key) }
        }
    }

    @Test(arguments: Vectors.vault?.accepted ?? [])
    func readerAcceptsWhatNoWriterWrites(_ vector: VaultVectorFile.Accepted) throws {
        let file = try input(vector.expected.file)
        #expect(sha256(file.data) == vector.expected.sha256)
        let password = try #require(vector.credential.password)
        let opened = try VaultContainer.open(file, password: password)
        let sink = try unpacked(file, opened)
        let want = vector.mutation.entries.map(\.item)
        #expect(sink.entries == want.map(\.0))
        #expect(sink.contents == want.map(\.1))
    }

    @Test("create, with its randomness and clock scripted, writes the empty vector byte for byte")
    func createReproducesEmpty() throws {
        let vector = try positive("empty")
        let inputs = vector.inputs
        let script = ScriptedRandom([inputs.vaultId, inputs.cek, inputs.keyId, inputs.salt, inputs.wrapNonce, inputs.noncePrefix]
            .map { Data(vectorHex: $0) })
        let writer = VaultWriter(iterations: inputs.iterations, random: script.next, now: fixedClock(inputs.writtenAt))
        let output = MemoryOutput()
        let sealed = try writer.create(password: inputs.password, to: output)
        #expect(script.isExhausted)
        #expect(output.data == (try Vectors.vaultFile(vector.expected.file)))
        #expect(sealed.containerHash.hex == vector.expected.sha256)
        #expect(sealed.header.bytes.hex == vector.expected.header)
        #expect(sealed.key.keyID.hex == inputs.keyId)
        #expect(bytes(sealed.key.cek).hex == inputs.cek)
    }

    @Test("save with the original nonce prefix and time reproduces the file; otherwise only those two change")
    func saveKeepsTheKeyFields() throws {
        let vector = try positive("few-files")
        let inputs = vector.inputs
        let file = try input(vector.expected.file)
        let opened = try VaultContainer.open(file, key: storedKey(inputs))

        let replay = VaultWriter(
            random: ScriptedRandom([Data(vectorHex: inputs.noncePrefix)]).next, now: fixedClock(inputs.writtenAt)
        )
        let replayed = MemoryOutput()
        _ = try replay.save(over: opened.header, key: opened.key, to: replayed) {
            try VaultContainer.decrypt(file, header: opened.header, key: opened.key, to: $0)
        }
        #expect(replayed.data == file.data)

        let items = try unpacked(file, opened)
        let added = zip(items.entries, items.contents).map { ($0, $1) }
            + [fileEntry("Archiv/nový.txt", "new\n", mtime: 1_800_000_000)]
        let prefix = Data(vectorHex: "0102030405060a")
        let writer = VaultWriter(random: ScriptedRandom([prefix]).next, now: fixedClock(1_800_000_123))
        let output = MemoryOutput()
        let saved = try writer.save(over: opened.header, key: opened.key, to: output) { try writeArchive(added, to: $0) }

        var expectedHeader = opened.header
        expectedHeader.writtenAt = 1_800_000_123
        expectedHeader.noncePrefix = prefix
        #expect(saved.header == expectedHeader)
        #expect(output.data.prefix(VaultContainer.wrapAADSize) == file.data.prefix(VaultContainer.wrapAADSize))
        #expect(output.data[69 ..< 129] == file.data[69 ..< 129])
        #expect(try VaultHeader.parse(MemoryInput(output.data)).header == expectedHeader)

        let reopened = try VaultContainer.open(MemoryInput(output.data), password: inputs.password)
        let read = try unpacked(MemoryInput(output.data), reopened)
        let want = added.sorted { $0.0.path.precomposedStringWithCanonicalMapping.utf8.lexicographicallyPrecedes($1.0.path.precomposedStringWithCanonicalMapping.utf8) }
        #expect(read.entries.map(\.path) == want.map(\.0.path).map(\.precomposedStringWithCanonicalMapping))
        #expect(reopened.containerHash == saved.containerHash)
        #expect(try plaintext(MemoryInput(output.data), reopened) == (try archive(added)))
    }

    @Test("save refuses a key of another key_id")
    func saveRefusesAForeignKey() throws {
        let vector = try positive("few-files")
        let file = try input(vector.expected.file)
        let opened = try VaultContainer.open(file, key: storedKey(vector.inputs))
        let foreign = VaultKey(keyID: Data(count: 16), cek: opened.key.cek)
        #expect(throws: VaultWriteError.keyMismatch) {
            try VaultWriter().save(over: opened.header, key: foreign, to: MemoryOutput()) {
                try VaultContainer.decrypt(file, header: opened.header, key: opened.key, to: $0)
            }
        }
    }

    @Test("a password change rotates the CEK: the old password and key open nothing, the new ones do")
    func changePasswordRotatesTheKey() throws {
        let vector = try positive("multi-segment")
        let inputs = vector.inputs
        let file = try input(vector.expected.file)
        let opened = try VaultContainer.open(file, key: storedKey(inputs))
        let newPassword = "orbit-lantern-quiet-river"
        let writer = VaultWriter(iterations: 100_000, now: fixedClock(1_800_000_000))
        let output = MemoryOutput()
        let changed = try writer.changePassword(of: opened.header, to: newPassword, output: output) {
            try VaultContainer.decrypt(file, header: opened.header, key: try VaultContainer.unwrap(opened.header, password: inputs.password), to: $0)
        }
        #expect(output.largestWrite <= VaultContainer.sealedSegmentSize)
        #expect(file.largestRead <= VaultContainer.sealedSegmentSize)

        #expect(changed.header.vaultID == opened.header.vaultID)
        #expect(changed.header.keyID != opened.header.keyID)
        #expect(changed.header.salt != opened.header.salt)
        #expect(changed.header.wrapNonce != opened.header.wrapNonce)
        #expect(changed.header.noncePrefix != opened.header.noncePrefix)
        #expect(bytes(changed.key.cek) != bytes(opened.key.cek))
        #expect(changed.header.keyID == changed.key.keyID)
        #expect(changed.header.writtenAt == 1_800_000_000)
        #expect(changed.size == file.size)

        let rewritten = MemoryInput(output.data)
        #expect(throws: VaultError.wrongPassword) { try VaultContainer.open(rewritten, password: inputs.password) }
        #expect(throws: VaultError.staleKey) { try VaultContainer.open(rewritten, key: opened.key) }
        let reopened = try VaultContainer.open(rewritten, password: newPassword)
        #expect(reopened.containerHash == changed.containerHash)
        #expect(bytes(reopened.key.cek) == bytes(changed.key.cek))
        #expect(try plaintext(rewritten, VaultContainer.open(rewritten, key: changed.key)) == (try plaintext(file, opened)))
    }

    @Test("a writer writes 600 000 iterations unless told otherwise")
    func writerDefaults() {
        #expect(VaultWriter().iterations == 600_000)
        #expect(VaultContainer.readableIterations.contains(VaultContainer.writeIterations))
    }

    @Test("the spec's version, limits and junk names match the Swift constants", .enabled(if: Vectors.vaultLauncher != nil))
    func specParity() throws {
        let text = try Vectors.vaultSpec()
        let match = try #require(text.firstMatch(of: /vaultFormatVersion: (\d+)/))
        #expect(UInt8(match.1) == VaultContainer.version)
        for name in VaultArchive.junkAnywhere.union(VaultArchive.junkAtRoot) {
            #expect(text.contains("`\(name)`"), "the spec does not name \(name)")
        }
        let terms = [
            "2^32 segments", "281 543 696 187 528", "8 589 934 591", "65 536", "65 552", "100 000 … 10 000 000",
            "600 000",
        ]
        for term in terms {
            #expect(text.contains(term), "the spec does not name \(term)")
        }
        #expect(VaultContainer.maxSegments == 1 << 32)
        #expect(VaultContainer.headerSize + VaultContainer.maxSegments * VaultContainer.sealedSegmentSize == 281_543_696_187_528)
        #expect(VaultArchive.maxContentSize == 8_589_934_591)
    }
}

@Suite("Vault container")
struct VaultContainerTests {
    @Test("a payload length has a layout only when every segment holds a byte and its tag", arguments: [
        (0, nil), (16, nil), (17, 1), (65_552, 1), (65_553, nil), (65_568, nil), (65_569, 2), (143_408, 3),
        (4096 * 65_552, 4096), ((1 << 32) * 65_552, 1 << 32), ((1 << 32) * 65_552 + 17, nil),
        ((1 << 32 + 1) * 65_552, nil), (Int.max, nil),
    ] as [(Int, Int?)])
    func segmentLayout(_ length: Int, _ count: Int?) {
        #expect(VaultContainer.segmentCount(payloadSize: length) == count)
    }

    @Test("a file of more than 2^32 segments is a bad header from its length alone")
    func oversizedFile() throws {
        let head = try Vectors.vaultFile("empty.cuevault").prefix(VaultContainer.headerSize)
        let largest = VaultContainer.headerSize + VaultContainer.maxSegments * VaultContainer.sealedSegmentSize
        #expect(try VaultHeader.parse(head, fileSize: largest) == VaultHeader.peek(head))
        for size in [largest + 17, largest + VaultContainer.sealedSegmentSize, Int.max] {
            #expect(throws: VaultError.badHeader) { try VaultHeader.parse(head, fileSize: size) }
        }
    }

    @Test("peek reads from a file's first 136 bytes the header parse reads with the file's length")
    func peekMatchesParse() throws {
        let vectors = try #require(Vectors.vault).positive
        for vector in vectors {
            let file = try input(vector.expected.file)
            #expect(try VaultHeader.peek(file.data.prefix(VaultContainer.headerSize)) == VaultHeader.parse(file).header)
        }
        let cut = try input("payload-cut-short.cuevault")
        #expect(throws: VaultError.badHeader) { try VaultHeader.parse(cut) }
        #expect(try VaultHeader.peek(cut.data.prefix(VaultContainer.headerSize)).vaultID.count == 16)
    }

    @Test("peek fails on what the header alone shows", arguments: [
        ("magic-wrong.cuevault", VaultError.notAVault), ("too-short-for-magic.cuevault", .notAVault),
        ("version-unknown.cuevault", .unsupportedVersion), ("header-cut.cuevault", .badHeader),
        ("iterations-too-low.cuevault", .badHeader), ("iterations-too-high.cuevault", .badHeader),
    ] as [(String, VaultError)])
    func peekFails(_ name: String, _ expected: VaultError) throws {
        let prefix = try Vectors.vaultFile(name).prefix(VaultContainer.headerSize)
        #expect(throws: expected) { try VaultHeader.peek(prefix) }
    }

    @Test("an empty archive is refused by the container writer")
    func emptyArchive() throws {
        let vector = try positive("empty")
        let header = try VaultHeader.parse(try input(vector.expected.file)).header
        let key = storedKey(vector.inputs)
        #expect(throws: VaultWriteError.archiveEmpty) { try VaultWriter().save(over: header, key: key, to: MemoryOutput()) { _ in } }
    }

    @Test("a writer takes a password of at least 8 code points in NFC and no unassigned code point")
    func passwordPolicy() throws {
        #expect(VaultPassword.isAcceptableNew("eight ch"))
        #expect(!VaultPassword.isAcceptableNew("seven c"))
        #expect(!VaultPassword.isAcceptableNew(""))
        #expect(VaultPassword.isAcceptableNew("\u{17e}lu\u{165}\u{e1}k12"))
        #expect(!VaultPassword.isAcceptableNew(String(repeating: "e\u{301}", count: 7)))
        #expect(VaultPassword.isAcceptableNew(String(repeating: "e\u{301}", count: 8)))
        #expect(!VaultPassword.isAcceptableNew("unassigned \u{378}"))
        let output = MemoryOutput()
        #expect(throws: VaultWriteError.weakPassword) { try VaultWriter(iterations: 100_000).create(password: "too sho", to: output) }
        #expect(output.data.isEmpty)
    }

    @Test("the bytes are the input in NFC and UTF-8, with case, dashes and whitespace kept")
    func canonicalization() {
        #expect(VaultPassword.canonicalBytes("Correct-Horse") == Data("Correct-Horse".utf8))
        #expect(VaultPassword.canonicalBytes(" a\tb ") == Data(" a\tb ".utf8))
        #expect(VaultPassword.canonicalBytes("") == Data())
        #expect(VaultPassword.canonicalBytes("e\u{301}") == Data("\u{e9}".utf8))
        #expect(VaultPassword.canonicalBytes("\u{fb01}") == Data("\u{fb01}".utf8))
    }

    @Test("an empty password derives the KEK the Python and Kotlin implementations derive")
    func emptyPassword() {
        let kek = VaultContainer.kek(password: "", salt: Data(count: 16), iterations: 100_000)
        #expect(bytes(kek).hex == "6ee86febb06531c5d2a4b2c83d34ea22364298c185656fdd12150276743e0d4d")
    }

    @Test("a single pass hands on what authenticated and stops at the first segment that does not")
    func singlePassStops() throws {
        let vector = try positive("multi-segment")
        let file = try input(vector.expected.file)
        let opened = try VaultContainer.open(file, key: storedKey(vector.inputs))
        let whole = try unpacked(file, opened)
        var flipped = file.data
        flipped[flipped.count - 1] ^= 1
        let sink = CollectingSink()
        #expect(throws: VaultError.corrupt) {
            try VaultContainer.unpack(MemoryInput(flipped), header: opened.header, key: opened.key, into: sink)
        }
        #expect(!sink.finished)
        #expect(sink.entries.count <= whole.entries.count)
        #expect(throws: VaultError.corrupt) {
            try VaultContainer.decrypt(MemoryInput(flipped), header: opened.header, key: opened.key, to: MemoryOutput())
        }
        // In one pass the archive's verdict may come before a later segment's, so only the failure counts.
        let truncated = MemoryInput(file.data.dropLast(VaultContainer.sealedSegmentSize))
        let cut = CollectingSink()
        #expect(throws: VaultError.self) { try VaultContainer.unpack(truncated, header: opened.header, key: opened.key, into: cut) }
        #expect(!cut.finished)
    }

    @Test("unwrap takes the master password alone, and a key of another key_id opens nothing")
    func unwrapAndStaleKey() throws {
        let vector = try positive("few-files")
        let file = try input(vector.expected.file)
        let header = try VaultHeader.parse(file).header
        let key = try VaultContainer.unwrap(header, password: vector.inputs.password)
        #expect(bytes(key.cek).hex == vector.inputs.cek)
        #expect(throws: VaultError.wrongPassword) { try VaultContainer.unwrap(header, password: "not-the-password") }
        let stale = VaultKey(keyID: Data(count: 16), cek: key.cek)
        #expect(!VaultContainer.opens(file, header: header, key: stale))
        #expect(throws: VaultError.staleKey) { try VaultContainer.unpack(file, header: header, key: stale, into: CollectingSink()) }
        let wrong = VaultKey(keyID: header.keyID, cek: SymmetricKey(size: .bits256))
        #expect(!VaultContainer.opens(file, header: header, key: wrong))
        #expect(VaultContainer.archiveSize(fileSize: file.size) == vector.expected.archiveSize)
    }
}

// A vault of `items`, in memory: created empty, then saved with them.
private nonisolated func sealed(_ items: [(VaultEntry, Data)], password: String = "streaming-test-password") throws -> Data {
    let writer = VaultWriter(iterations: 100_000)
    let created = try writer.create(password: password, to: MemoryOutput())
    let output = MemoryOutput()
    _ = try writer.save(over: created.header, key: created.key, to: output) { try writeArchive(items, to: $0) }
    return output.data
}

@Suite("Vault streaming")
struct VaultStreamingTests {
    private static let password = "streaming-test-password"

    // Content that crosses segment boundaries at different offsets, an empty file and folders.
    private static func items() -> [(VaultEntry, Data)] {
        func pattern(_ count: Int, _ seed: UInt8) -> Data {
            Data((0 ..< count).map { UInt8(truncatingIfNeeded: $0 * 31) ^ seed })
        }
        return [
            dirEntry("docs/", mtime: 1_700_000_000),
            fileEntry("docs/a.bin", bytes: pattern(VaultContainer.segmentSize - 1, 1), mtime: 1_700_000_001),
            fileEntry("docs/b.bin", bytes: pattern(VaultContainer.segmentSize, 2), mtime: 1_700_000_002),
            fileEntry("docs/c.bin", bytes: pattern(3 * VaultContainer.segmentSize + 777, 3), mtime: 1_700_000_003),
            dirEntry("docs/empty/", mtime: 1_700_000_004),
            fileEntry("zero", bytes: Data(), mtime: 1_700_000_005),
            fileEntry("\u{10d}.txt", "x", mtime: 1_700_000_006),
            fileEntry("tail.bin", bytes: pattern(130_001, 4), mtime: 1_700_000_007),
        ]
    }

    @Test("a multi-segment vault seals and opens through files, a segment at a time at most")
    func throughFiles() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "big.cuevault")
        let items = Self.items()
        let tracker = ReadTracker()
        let written: SealedVault
        do {
            let output = try openFile(url, write: true)
            let created = try VaultWriter(iterations: 100_000).create(password: Self.password, to: MemoryOutput())
            written = try VaultWriter().save(over: created.header, key: created.key, to: output) {
                try writeArchive(items, to: $0, tracker: tracker)
            }
        }
        #expect(tracker.largest <= VaultContainer.segmentSize)
        let file = try openFile(url)
        #expect(file.size == written.size)
        #expect(file.size > 5 * VaultContainer.sealedSegmentSize)
        let opened = try VaultContainer.open(file, password: Self.password)
        #expect(opened.containerHash == written.containerHash)
        let sink = try unpacked(file, opened)
        let want = items.sorted { $0.0.path.utf8.lexicographicallyPrecedes($1.0.path.utf8) }
        #expect(sink.entries == want.map(\.0))
        #expect(sink.contents == want.map(\.1))
        #expect(sink.largestChunk <= VaultContainer.segmentSize)
    }

    @Test("an archive parses the same whatever pieces it comes in", arguments: [1, 511, 512, 513, 4096, 65_536, 1 << 20])
    func anyPieces(_ chunk: Int) throws {
        let items = Self.items()
        let archive = try archive(items)
        let sink = try parse(archive, chunk: chunk)
        #expect(sink.entries == items.sorted { $0.0.path.utf8.lexicographicallyPrecedes($1.0.path.utf8) }.map(\.0))
        #expect(sink.largestChunk <= chunk)
    }

    @Test("unpacked onto a folder in one pass, a vault snapshots alike until a file changes, even in the same second")
    func unchangedAfterExtraction() throws {
        let items = Self.items()
        let file = MemoryInput(try sealed(items))
        let opened = try VaultContainer.open(file, password: Self.password)
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = try folderDescriptor(folder)
        let unlocked = try VaultSessionFill.fill(file, header: opened.header, key: opened.key, into: root)
        let read = try lockSnapshot(root)
        #expect(read.scan.foreignDotUnderscore.isEmpty)
        #expect(read.snapshot == unlocked)
        #expect(Set(read.scan.entries.map(\.path)) == Set(items.map(\.0.path).map { $0.precomposedStringWithCanonicalMapping }))

        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: folder.appending(path: "docs").path
        )
        try Data([0]).write(to: folder.appending(path: ".DS_Store"))
        #expect(try lockSnapshot(root).snapshot == unlocked)

        // Same length, the same whole second: only the nanoseconds tell.
        let c = folder.appending(path: "docs/c.bin")
        var content = try Data(contentsOf: c)
        content[VaultContainer.segmentSize + 5] ^= 1
        try content.write(to: c)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_003.25)], ofItemAtPath: c.path)
        #expect(try lockSnapshot(root).snapshot != unlocked)
    }

    @Test("a lock seals the changed folder in one pass, and it opens to what the folder holds")
    func lockRoundTrip() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = try folderDescriptor(folder)
        let file = MemoryInput(try sealed(Self.items()))
        let opened = try VaultContainer.open(file, password: Self.password)
        let unlocked = try VaultSessionFill.fill(file, header: opened.header, key: opened.key, into: root)
        try Data("added".utf8).write(to: folder.appending(path: "docs/new.txt"))
        let (scan, snapshot) = try lockSnapshot(root)
        #expect(snapshot != unlocked)
        let plan = try VaultArchive.plan(scan.entries)
        let output = MemoryOutput()
        let saved = try VaultWriter().save(over: opened.header, key: opened.key, to: output) { sealer in
            try VaultArchive.feed(plan.entries, into: VaultArchiveWriter(output: sealer)) {
                try root.openFile(scan.entries[plan.sources[$0]].components)
            }
        }
        #expect(output.largestWrite <= VaultContainer.sealedSegmentSize)
        #expect(saved.size == VaultContainer.fileSize(archiveSize: plan.size))
        let reopened = try VaultContainer.open(MemoryInput(output.data), key: saved.key)
        #expect(reopened.archiveSize == plan.size)
        let again = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: again) }
        let refilled = try VaultSessionFill.fill(MemoryInput(output.data), header: reopened.header, key: reopened.key, into: try folderDescriptor(again))
        #expect(refilled.count == snapshot.count)
        #expect(try Data(contentsOf: again.appending(path: "docs/new.txt")) == Data("added".utf8))
    }

    @Test("a file that grows or shrinks behind its entry fails the archive")
    func lengthChecked() throws {
        let (entry, _) = fileEntry("a", "abc")
        let plan = try VaultArchive.plan([entry])
        for content in [Data("ab".utf8), Data("abcd".utf8)] {
            #expect(throws: VaultStreamError.self) {
                try VaultArchive.feed(plan.entries, into: VaultArchiveWriter(output: MemoryOutput())) { _ in DataReader(content) }
            }
        }
    }
}

// Header blocks and content in the order given, with no profile checks, for the reader's cases.
private nonisolated func craftedArchive(_ blocks: [Data], end: Data = VaultArchive.empty) -> Data {
    blocks.reduce(Data(), +) + end
}

private nonisolated func tarHeader(_ path: String, isDirectory: Bool = false, size: Int = 0) -> Data {
    let bytes = Array(path.utf8)
    let (prefix, name) = VaultArchive.split(bytes) ?? ([], bytes)
    return VaultArchive.headerBlock(name: name, prefix: prefix, isDirectory: isDirectory, size: size, mtime: 0)
}

@Suite("Vault archive")
struct VaultArchiveTests {
    @Test("entries sort by path bytes with the directories' slash, whatever order they come in")
    func order() throws {
        let entries = [fileEntry("a/x"), fileEntry("a.txt"), dirEntry("a/"), fileEntry("a-b"), fileEntry("B"), fileEntry("ž")]
        let read = try parse(try archive(entries.reversed()))
        #expect(read.entries.map(\.path) == ["B", "a-b", "a.txt", "a/", "a/x", "ž"])
    }

    @Test("the writer normalizes paths to NFC and clamps the mtime")
    func normalization() throws {
        let read = try parse(try archive([
            fileEntry("c\u{30c}te\u{30c}te.txt", mtime: -5), fileEntry("big", mtime: VaultArchive.maxMtime + 1),
        ]))
        #expect(read.entries.map { Array($0.path.utf8) } == [Array("big".utf8), Array("\u{10d}t\u{11b}te.txt".utf8)])
        #expect(read.entries.map(\.mtime) == [VaultArchive.maxMtime, 0])
    }

    @Test("an empty vault's archive is two zero blocks")
    func empty() throws {
        #expect(try archive([]) == VaultArchive.empty)
        let read = try parse(VaultArchive.empty)
        #expect(read.entries.isEmpty && read.finished)
    }

    @Test("the plan refuses what the profile forbids, from the paths and sizes alone", arguments: [
        ([fileEntry("../x")], VaultWriteError.invalidPath("../x")),
        ([fileEntry("/abs")], .invalidPath("/abs")),
        ([dirEntry("a//")], .invalidPath("a//")),
        ([dirEntry("a/"), fileEntry("a/./b")], .invalidPath("a/./b")),
        ([fileEntry("dir/")], .invalidPath("dir/")),
        ([dirEntry("nodir")], .invalidPath("nodir")),
        ([fileEntry("nul\0")], .invalidPath("nul\0")),
        ([fileEntry("")], .invalidPath("")),
        ([fileEntry("a/b")], .missingParent("a/b")),
        ([fileEntry("a"), fileEntry("a/b")], .missingParent("a/b")),
        ([(VaultEntry(path: "d/", isDirectory: true, mtime: 0, size: 1), Data())], .directoryWithContent("d/")),
        ([fileEntry("x"), dirEntry("x/")], .duplicatePath("x/")),
        ([fileEntry("\u{e9}"), fileEntry("e\u{301}")], .duplicatePath("e\u{301}")),
        ([fileEntry(String(repeating: "n", count: 101))], .pathTooLong(String(repeating: "n", count: 101))),
    ] as [([(VaultEntry, Data)], VaultWriteError)])
    func planRefuses(_ items: [(VaultEntry, Data)], _ error: VaultWriteError) {
        #expect(throws: error) { try VaultArchive.plan(items.map(\.0)) }
    }

    @Test("a path splits at the longest prefix of at most 155 bytes that leaves 1 to 100 for the name")
    func split() throws {
        let hundred = Array(String(repeating: "n", count: 100).utf8)
        #expect(VaultArchive.split(hundred)! == ([], hundred))
        let a = Array(String(repeating: "a", count: 155).utf8), b = Array(String(repeating: "b", count: 100).utf8)
        let longest = a + [UInt8(ascii: "/")] + b
        #expect(VaultArchive.split(longest)! == (a, b))
        #expect(VaultArchive.split(longest + Array("x".utf8)) == nil)
        let twoCuts = Array("p/".utf8) + b
        #expect(VaultArchive.split(twoCuts)! == (Array("p".utf8), b))
    }

    @Test("the plan refuses a file over 8 GiB and an archive over 2^32 segments from the sizes alone")
    func oversized() {
        let tooLarge = VaultEntry(path: "big", isDirectory: false, mtime: 0, size: VaultArchive.maxContentSize + 1)
        #expect(throws: VaultWriteError.fileTooLarge("big")) { try VaultArchive.plan([tooLarge]) }
        let count = VaultContainer.largestArchive / (VaultArchive.maxContentSize + 1)
        let files = (0 ..< count).map { VaultEntry(path: "f\($0)", isDirectory: false, mtime: 0, size: VaultArchive.maxContentSize) }
        let total = VaultArchive.size(contentSizes: files.map(\.size))
        #expect(total > VaultContainer.largestArchive)
        #expect(throws: VaultWriteError.archiveTooLarge(total)) { try VaultArchive.plan(files) }
    }

    @Test("the reader rejects what breaks the profile", arguments: [
        ("not whole blocks", Data(count: 1536 + 1)),
        ("shorter than the end marker", Data(count: 512)),
        ("record padding after the end", craftedArchive([tarHeader("a")], end: Data(count: 10_240 - 512))),
        ("a single zero block at the end", craftedArchive([tarHeader("a")], end: Data(count: 512)) + tarHeader("b") + Data(count: 1024)),
        ("garbage after the end", craftedArchive([tarHeader("a")]) + Data([1]) + Data(count: 511)),
        ("a file inside a file", craftedArchive([tarHeader("a"), tarHeader("a/b")])),
        ("a file and a directory of the same path", craftedArchive([tarHeader("a/", isDirectory: true), tarHeader("a")])),
        ("a directory with a size", craftedArchive([tarHeader("d/", isDirectory: true, size: 512), Data(count: 512)])),
        ("content past the end", craftedArchive([tarHeader("a", size: 1025)], end: Data(count: 1024))),
        ("a directory path without its slash", craftedArchive([tarHeader("d", isDirectory: true)])),
        ("no end marker", tarHeader("a") + tarHeader("b")),
    ] as [(String, Data)])
    func readerRejects(_ reason: String, _ archive: Data) {
        for chunk in [7, 512, 65_536] {
            #expect(throws: VaultError.badArchive, "\(reason)") { try parse(archive, chunk: chunk) }
        }
    }

    @Test("the reader checks the checksum, the magic, the octal fields and the typeflag", arguments: [
        (148, Array("000000\0\0".utf8)), (257, Array("ustar ".utf8)), (263, Array("  ".utf8)),
        (124, Array("0000000000 \0".utf8)), (136, Array("0000000008\0\0".utf8)), (124, Array("00000000000 ".utf8)),
        (156, Array("1".utf8)), (156, [0]), (0, [0]),
    ] as [(Int, [UInt8])])
    func readerChecksFields(_ offset: Int, _ value: [UInt8]) {
        var header = [UInt8](tarHeader("a"))
        header.replaceSubrange(offset ..< offset + value.count, with: value)
        if offset != 148 {
            let sum = header[..<148].reduce(8 * 0x20) { $0 + Int($1) } + header[156...].reduce(0) { $0 + Int($1) }
            let digits = Array(String(sum, radix: 8).utf8)
            header.replaceSubrange(148 ..< 156, with: [UInt8](repeating: UInt8(ascii: "0"), count: 6 - digits.count) + digits + [0, 0x20])
        }
        #expect(throws: VaultError.badArchive) { try parse(craftedArchive([Data(header)])) }
    }

    @Test("the reader ignores the fields the profile leaves free and implies missing parents")
    func readerIgnores() throws {
        var header = [UInt8](tarHeader("deep/er/a", size: 3))
        header.replaceSubrange(100 ..< 108, with: Array("0000777\0".utf8))
        header.replaceSubrange(157 ..< 160, with: Array("lnk".utf8))
        header.replaceSubrange(265 ..< 268, with: Array("bob".utf8))
        header.replaceSubrange(500 ..< 512, with: [UInt8](repeating: 0x41, count: 12))
        let sum = header[..<148].reduce(8 * 0x20) { $0 + Int($1) } + header[156...].reduce(0) { $0 + Int($1) }
        let digits = Array(String(sum, radix: 8).utf8)
        header.replaceSubrange(148 ..< 156, with: [UInt8](repeating: UInt8(ascii: "0"), count: 6 - digits.count) + digits + [0, 0x20])
        var content = Data("abc".utf8)
        content.append(Data(repeating: 0xee, count: 509))
        let read = try parse(craftedArchive([Data(header), content]))
        #expect(read.entries == [VaultEntry(path: "deep/er/a", isDirectory: false, mtime: 0, size: 3)])
        #expect(read.contents == [Data("abc".utf8)])
    }

    @Test("the junk filter leaves out .DS_Store and ._ files anywhere and the volume folders at the top", arguments: [
        (".DS_Store", false, true), (".DS_Store", true, true), ("._photo.jpg", false, true), ("._", true, true),
        (".Trashes", true, true), (".Trashes", false, false), (".fseventsd", true, true), (".Spotlight-V100", true, true),
        (".TemporaryItems", true, true), (".DocumentRevisions-V100", true, true), (".metadata_never_index", true, true),
        (".metadata_never_index", false, false), (".gitignore", true, false), ("_x", true, false), ("DS_Store", true, false),
        (".ds_store", true, false), (".DS_Store.txt", false, false), ("._\u{301}x", false, true),
    ] as [(String, Bool, Bool)])
    func junk(_ name: String, _ atRoot: Bool, _ junk: Bool) {
        #expect(VaultArchive.isJunk(name: name, atRoot: atRoot) == junk)
    }

    @Test("a scan through the folder's descriptor leaves out the junk, keeps empty directories and refuses links")
    func directory() throws {
        let manager = FileManager.default
        let root = try temporaryDirectory()
        defer { try? manager.removeItem(at: root) }
        func make(_ path: String, _ content: String? = nil) throws {
            let url = root.appending(path: path)
            if let content {
                try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(content.utf8).write(to: url)
            } else {
                try manager.createDirectory(at: url, withIntermediateDirectories: true)
            }
        }
        try make("notes.txt", "hello")
        try make(".DS_Store", "junk")
        try make("._notes.txt", "junk")
        try make(".Trashes/old.txt", "junk")
        try make(".metadata_never_index", "")
        try make("docs/.DS_Store", "junk")
        try make("docs/.Trashes/kept.txt", "kept")
        try make("docs/c\u{30c}te\u{30c}te.txt", "nfd")
        try make("empty")
        try manager.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_767_225_600.7)], ofItemAtPath: root.appending(path: "notes.txt").path
        )

        let folder = try folderDescriptor(root)
        let scan = try VaultArchive.scan(folder)
        let plan = try VaultArchive.plan(scan.entries)
        let output = MemoryOutput()
        try VaultArchive.feed(plan.entries, into: VaultArchiveWriter(output: output)) {
            try folder.openFile(scan.entries[plan.sources[$0]].components)
        }
        let read = try parse(output.data)
        #expect(read.entries.map(\.path) == ["docs/", "docs/.Trashes/", "docs/.Trashes/kept.txt", "docs/\u{10d}t\u{11b}te.txt", "empty/", "notes.txt"])
        #expect(read.contents.last == Data("hello".utf8))
        #expect(read.entries.last?.mtime == 1_767_225_600)
        #expect(plan.size == output.data.count)

        try manager.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: root.appending(path: "notes.txt"))
        #expect(throws: VaultWriteError.unsupportedItem("link")) { try VaultArchive.scan(folder) }
        try manager.removeItem(at: root.appending(path: "link"))
        #expect(mkfifo(root.appending(path: "docs/fifo").path, 0o600) == 0)
        #expect(throws: VaultWriteError.unsupportedItem("docs/fifo")) { try VaultArchive.scan(folder) }
    }
}
