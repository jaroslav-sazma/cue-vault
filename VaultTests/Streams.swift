import Foundation
import Testing

// In-memory ends of the streams, for the tests only; each records the largest piece it saw, so a
// test can tell that nothing asked for or handed over more than a segment at a time.
nonisolated final class MemoryInput: VaultRandomInput {
    let data: Data
    private(set) var largestRead = 0

    init(_ data: Data) {
        self.data = data
    }

    var size: Int { data.count }

    func read(at offset: Int, count: Int) throws -> Data {
        largestRead = max(largestRead, count)
        guard offset >= 0, count >= 0, offset + count <= data.count else { throw VaultStreamError.shortRead }
        return Data(data[data.startIndex + offset ..< data.startIndex + offset + count])
    }
}

nonisolated final class MemoryOutput: VaultByteWriter {
    private(set) var data = Data()
    private(set) var largestWrite = 0

    func write(_ bytes: Data) {
        largestWrite = max(largestWrite, bytes.count)
        data.append(bytes)
    }
}

nonisolated final class DataReader: VaultByteReader {
    private var rest: Data
    private let tracker: ReadTracker?

    init(_ data: Data, tracker: ReadTracker? = nil) {
        rest = data
        self.tracker = tracker
    }

    func read(upTo count: Int) -> Data {
        tracker?.largest = max(tracker?.largest ?? 0, count)
        let chunk = Data(rest.prefix(count))
        rest = Data(rest.dropFirst(chunk.count))
        return chunk
    }
}

nonisolated final class ReadTracker {
    var largest = 0
}

nonisolated final class CollectingSink: VaultArchiveSink {
    private(set) var entries: [VaultEntry] = []
    private(set) var contents: [Data] = []
    private(set) var largestChunk = 0
    private(set) var finished = false

    func begin(_ entry: VaultEntry) {
        entries.append(entry)
        contents.append(Data())
    }

    func content(_ bytes: Data) {
        largestChunk = max(largestChunk, bytes.count)
        contents[contents.count - 1].append(bytes)
    }

    func end() {}

    func finish() {
        finished = true
    }
}

nonisolated func fileEntry(_ path: String, _ content: String = "", mtime: Int = 1_767_225_600) -> (VaultEntry, Data) {
    let bytes = Data(content.utf8)
    return (VaultEntry(path: path, isDirectory: false, mtime: mtime, size: bytes.count), bytes)
}

nonisolated func fileEntry(_ path: String, bytes: Data, mtime: Int = 1_767_225_600) -> (VaultEntry, Data) {
    (VaultEntry(path: path, isDirectory: false, mtime: mtime, size: bytes.count), bytes)
}

nonisolated func dirEntry(_ path: String, mtime: Int = 1_767_225_600) -> (VaultEntry, Data) {
    (VaultEntry(path: path, isDirectory: true, mtime: mtime), Data())
}

// The archive of the entries through the plan and the streaming writer.
nonisolated func archive(_ items: [(VaultEntry, Data)]) throws -> Data {
    let output = MemoryOutput()
    try writeArchive(items, to: output)
    return output.data
}

nonisolated func writeArchive(_ items: [(VaultEntry, Data)], to output: any VaultByteWriter, tracker: ReadTracker? = nil) throws {
    let plan = try VaultArchive.plan(items.map(\.0))
    try VaultArchive.feed(plan.entries, into: VaultArchiveWriter(output: output)) {
        DataReader(items[plan.sources[$0]].1, tracker: tracker)
    }
}

// An archive fed to the parser in pieces of `chunk` bytes, as segments would bring it.
nonisolated func parse(_ archive: Data, chunk: Int = VaultContainer.segmentSize) throws -> CollectingSink {
    var parser = VaultArchiveParser(archiveSize: archive.count)
    let sink = CollectingSink()
    for start in stride(from: 0, to: archive.count, by: chunk) {
        let base = archive.startIndex + start
        try parser.feed(archive[base ..< min(base + chunk, archive.endIndex)], into: sink)
    }
    try parser.finish(into: sink)
    return sink
}

nonisolated func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "vault-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

// A temporary folder as the vault's mount point, its check of the volume answered yes.
nonisolated func folderDescriptor(_ url: URL) throws -> VaultDirectory {
    try VaultDirectory.open(url.path(percentEncoded: false)) { _ in true }
}

// What a lock reads from a folder: its scan and the snapshot it makes of it.
nonisolated func lockSnapshot(_ root: VaultDirectory) throws -> (scan: VaultScan, snapshot: VaultSnapshot) {
    let scan = try VaultArchive.scan(root)
    return (scan, VaultSnapshot(scan))
}

// The archive of a vault, read back through `unpack`.
nonisolated func unpacked(_ input: some VaultRandomInput, _ opened: OpenedVault) throws -> CollectingSink {
    let sink = CollectingSink()
    try VaultContainer.unpack(input, header: opened.header, key: opened.key, into: sink)
    #expect(sink.finished)
    return sink
}

nonisolated func plaintext(_ input: some VaultRandomInput, _ opened: OpenedVault) throws -> Data {
    let output = MemoryOutput()
    try VaultContainer.decrypt(input, header: opened.header, key: opened.key, to: output)
    return output.data
}

nonisolated func openFile(_ url: URL, write: Bool = false) throws -> VaultDescriptor {
    let path = url.path(percentEncoded: false)
    let descriptor = write ? open(path, O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600) : open(path, O_RDONLY | O_CLOEXEC)
    guard descriptor >= 0 else { throw VaultStreamError.system(errno, path) }
    return try VaultDescriptor(owning: descriptor)
}
