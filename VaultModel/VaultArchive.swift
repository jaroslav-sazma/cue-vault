import Darwin
import Foundation

// A directory's path ends in "/". Paths compare by their UTF-8 bytes: String's == would equate an
// NFD path with its NFC twin, which the archive profile tells apart. `size` is a file's content
// length, 0 for a directory; the content itself only ever streams past.
nonisolated struct VaultEntry: Equatable, Sendable {
    var path: String
    var isDirectory: Bool
    var mtime: Int
    var size: Int

    init(path: String, isDirectory: Bool, mtime: Int, size: Int = 0) {
        self.path = path
        self.isDirectory = isDirectory
        self.mtime = mtime
        self.size = size
    }

    static func == (a: VaultEntry, b: VaultEntry) -> Bool {
        a.path.utf8.elementsEqual(b.path.utf8) && a.isDirectory == b.isDirectory && a.mtime == b.mtime && a.size == b.size
    }

    // Split on the "/" byte, as the reader checked the path.
    var components: [[UInt8]] {
        Array(path.utf8).split(separator: UInt8(ascii: "/")).map(Array.init)
    }
}

// What an archive streams into, entry by entry: `begin`, the content in pieces of a segment or
// less, `end`; `finish` after the last entry.
nonisolated protocol VaultArchiveSink: AnyObject {
    func begin(_ entry: VaultEntry) throws
    func content(_ bytes: Data) throws
    func end() throws
    func finish() throws
}

// The entries a lock writes, in the archive's order with their paths in NFC; `sources` gives each
// one's index among the entries it was made from, which are read by their own paths.
nonisolated struct VaultArchivePlan: Sendable {
    var entries: [VaultEntry]
    var sources: [Int]
    var size: Int
}

nonisolated struct VaultScan: Sendable {
    var entries: [VaultEntry]
    // The nanoseconds of each entry's modification time, which the archive does not keep.
    var nanoseconds: [Int]
    var foreignDotUnderscore: [String]
}

// The strict ustar profile of the spec's "Archive". Path rules run on UTF-8 bytes, where "/" is
// always a byte of its own, so that a combining mark after a "/" cannot hide it the way it would
// inside a Swift Character.
nonisolated enum VaultArchive {
    static let blockSize = 512
    static let nameSize = 100
    static let prefixSize = 155
    static let maxMtime = 8_589_934_591
    static let maxContentSize = 8_589_934_591
    static let empty = Data(count: 2 * blockSize)

    static let junkAnywhere: Set<String> = [".DS_Store"]
    static let junkAtRoot: Set<String> = [
        ".fseventsd", ".Spotlight-V100", ".Trashes", ".TemporaryItems", ".DocumentRevisions-V100",
        ".metadata_never_index",
    ]

    fileprivate static let slash = UInt8(ascii: "/")

    static func isJunk(name: String, atRoot: Bool) -> Bool {
        let bytes = Array(name.utf8)
        func listed(_ names: Set<String>) -> Bool { names.contains { Array($0.utf8) == bytes } }
        return listed(junkAnywhere) || bytes.starts(with: "._".utf8) || (atRoot && listed(junkAtRoot))
    }

    static func size(contentSizes: some Sequence<Int>) -> Int {
        contentSizes.reduce(2 * blockSize) { $0 + blockSize + padded($1) }
    }

    fileprivate static func padded(_ size: Int) -> Int {
        (size + blockSize - 1) / blockSize * blockSize
    }

    static func isValidPath(_ path: [UInt8], isDirectory: Bool) -> Bool {
        guard path.last == slash ? isDirectory : !isDirectory, path.first != slash, !path.contains(0) else {
            return false
        }
        let body = isDirectory ? path.dropLast() : path[...]
        return !body.split(separator: slash, omittingEmptySubsequences: false).contains {
            $0.isEmpty || $0.elementsEqual([UInt8(ascii: ".")]) || $0.elementsEqual([UInt8(ascii: "."), UInt8(ascii: ".")])
        }
    }

    // The longest prefix of at most 155 bytes that leaves 1–100 bytes for the name.
    static func split(_ path: [UInt8]) -> (prefix: [UInt8], name: [UInt8])? {
        guard path.count > nameSize else { return ([], path) }
        var cut = min(prefixSize, path.count - 2)
        while cut > 0, path.count - cut - 1 <= nameSize {
            if path[cut] == slash { return (Array(path[..<cut]), Array(path[(cut + 1)...])) }
            cut -= 1
        }
        return nil
    }

    fileprivate static func key(_ path: [UInt8]) -> [UInt8] {
        path.last == slash ? Array(path.dropLast()) : path
    }

    // Every check of the writer, from the paths and sizes alone, before any content is read.
    static func plan(_ entries: [VaultEntry]) throws(VaultWriteError) -> VaultArchivePlan {
        var byKey: [[UInt8]: (path: [UInt8], index: Int)] = [:]
        for (index, entry) in entries.enumerated() {
            let path = Array(entry.path.precomposedStringWithCanonicalMapping.utf8)
            guard isValidPath(path, isDirectory: entry.isDirectory) else { throw .invalidPath(entry.path) }
            guard !(entry.isDirectory && entry.size != 0) else { throw .directoryWithContent(entry.path) }
            guard entry.size >= 0, entry.size <= maxContentSize else { throw .fileTooLarge(entry.path) }
            let key = key(path)
            guard byKey[key] == nil else { throw .duplicatePath(entry.path) }
            byKey[key] = (path, index)
        }
        for (key, item) in byKey {
            let parts = key.split(separator: slash, omittingEmptySubsequences: false)
            for depth in 1 ..< parts.count {
                let parent = Array(parts[..<depth].joined(separator: [slash]))
                guard let found = byKey[parent], entries[found.index].isDirectory else {
                    throw .missingParent(entries[item.index].path)
                }
            }
        }
        let total = size(contentSizes: entries.map(\.size))
        guard total <= VaultContainer.largestArchive else { throw .archiveTooLarge(total) }
        let sorted = byKey.values.sorted { $0.path.lexicographicallyPrecedes($1.path) }
        for item in sorted where split(item.path) == nil {
            throw .pathTooLong(entries[item.index].path)
        }
        return VaultArchivePlan(
            entries: sorted.map { item in
                var entry = entries[item.index]
                entry.path = String(decoding: item.path, as: UTF8.self)
                return entry
            },
            sources: sorted.map(\.index), size: total
        )
    }

    // The entries into `sink`, each file's content read from what `open` gives for its index, a
    // segment at a time; a file of another length than its entry's fails.
    static func feed(_ entries: [VaultEntry], into sink: any VaultArchiveSink, open: (Int) throws -> any VaultByteReader) throws {
        for (index, entry) in entries.enumerated() {
            try sink.begin(entry)
            if !entry.isDirectory {
                let reader = try open(index)
                var remaining = entry.size
                while remaining > 0 {
                    let chunk = try reader.read(upTo: min(remaining, VaultContainer.segmentSize))
                    guard !chunk.isEmpty else { throw VaultStreamError.shortRead }
                    try sink.content(chunk)
                    remaining -= chunk.count
                }
                guard try reader.read(upTo: 1).isEmpty else { throw VaultStreamError.changed }
            }
            try sink.end()
        }
        try sink.finish()
    }

    private static func octal(_ value: Int, digits: Int) -> [UInt8] {
        let text = Array(String(value, radix: 8).utf8)
        return [UInt8](repeating: UInt8(ascii: "0"), count: digits - text.count) + text
    }

    static func headerBlock(name: [UInt8], prefix: [UInt8], isDirectory: Bool, size: Int, mtime: Int) -> Data {
        var block = [UInt8](repeating: 0, count: blockSize)
        func put(_ offset: Int, _ bytes: some Collection<UInt8>) {
            block.replaceSubrange(offset ..< offset + bytes.count, with: bytes)
        }
        let zero7 = Array("0000000\0".utf8)
        put(0, name)
        put(100, Array((isDirectory ? "0000755\0" : "0000644\0").utf8))
        put(108, zero7)
        put(116, zero7)
        put(124, octal(size, digits: 11) + [0])
        put(136, octal(mtime, digits: 11) + [0])
        put(148, [UInt8](repeating: 0x20, count: 8))
        put(156, [isDirectory ? UInt8(ascii: "5") : UInt8(ascii: "0")])
        put(257, Array("ustar\0".utf8))
        put(263, Array("00".utf8))
        put(329, zero7)
        put(337, zero7)
        put(345, prefix)
        put(148, octal(block.reduce(0) { $0 + Int($1) }, digits: 6) + [0, 0x20])
        return Data(block)
    }

    fileprivate static func parseOctal(_ field: ArraySlice<UInt8>, digits: Int, terminator: [UInt8]) throws(VaultError) -> Int {
        guard field.count == digits + terminator.count, field.suffix(terminator.count).elementsEqual(terminator) else {
            throw .badArchive
        }
        var value = 0
        for byte in field.prefix(digits) {
            guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "7") else { throw .badArchive }
            value = value * 8 + Int(byte - UInt8(ascii: "0"))
        }
        return value
    }

    fileprivate static func text(_ field: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        field.firstIndex(of: 0).map { field[..<$0] } ?? field
    }

    static let appleDoubleMagic: [UInt8] = [0x00, 0x05, 0x16, 0x07]

    // The writer's input from a volume, through the descriptor of its root and following no link,
    // with the macOS junk left out. Only regular files and directories may go in. A "._" item that is
    // no AppleDouble file is left out all the same, but its path comes back, so that a lock can refuse
    // to lose it.
    static func scan(_ root: VaultDirectory) throws -> VaultScan {
        var entries: [VaultEntry] = []
        var nanoseconds: [Int] = []
        var foreign: [String] = []
        var pending: [(components: [[UInt8]], relative: String)] = [([], "")]
        while let (components, relative) = pending.popLast() {
            for item in try root.list(components) {
                let name = String(decoding: item.name, as: UTF8.self)
                let path = relative + name
                guard !isJunk(name: name, atRoot: relative.isEmpty) else {
                    if name.utf8.starts(with: "._".utf8), !isAppleDouble(item, in: components, root: root) {
                        foreign.append(path)
                    }
                    continue
                }
                switch item.type {
                case S_IFDIR:
                    entries.append(VaultEntry(path: path + "/", isDirectory: true, mtime: item.mtime))
                    pending.append((components + [item.name], path + "/"))
                case S_IFREG:
                    entries.append(VaultEntry(path: path, isDirectory: false, mtime: item.mtime, size: item.size))
                default:
                    throw VaultWriteError.unsupportedItem(path)
                }
                nanoseconds.append(item.nanoseconds)
            }
        }
        return VaultScan(entries: entries, nanoseconds: nanoseconds, foreignDotUnderscore: foreign.sorted())
    }

    private static func isAppleDouble(_ item: VaultDirectory.Listed, in components: [[UInt8]], root: VaultDirectory) -> Bool {
        guard item.type == S_IFREG, let file = try? root.openFile(components + [item.name]) else { return false }
        return (try? file.read(upTo: appleDoubleMagic.count)).map { [UInt8]($0) } == appleDoubleMagic
    }
}

// The reader's side of the profile, fed the archive in pieces as they are decrypted: everything the
// spec's "What a reader checks" lists, and nothing it tells a reader to ignore. Each entry reaches
// the sink once its header block checked out; whether a file was used as a folder is known only at
// the end, so a sink that writes anything gets an archive that `open` verified whole first.
nonisolated struct VaultArchiveParser {
    private enum State {
        case header
        case content(remaining: Int, padding: Int)
        case padding(Int)
        // After the first zero block, the one more that ends the archive.
        case trailer(Int)
        case ended
    }

    private let archiveSize: Int
    private var state = State.header
    private var position = 0
    private var block = Data(capacity: VaultArchive.blockSize)
    private var kinds: [[UInt8]: Bool] = [:]

    init(archiveSize: Int) {
        self.archiveSize = archiveSize
    }

    private var sizeFits: Bool {
        archiveSize.isMultiple(of: VaultArchive.blockSize) && archiveSize >= 2 * VaultArchive.blockSize
    }

    mutating func feed(_ chunk: Data, into sink: any VaultArchiveSink) throws {
        guard sizeFits else { throw VaultError.badArchive }
        var rest = chunk[...]
        while !rest.isEmpty {
            switch state {
            case .header:
                let take = min(VaultArchive.blockSize - block.count, rest.count)
                block.append(contentsOf: rest.prefix(take))
                rest = rest.dropFirst(take)
                position += take
                if block.count == VaultArchive.blockSize {
                    try headerBlock(into: sink)
                    block.removeAll(keepingCapacity: true)
                }
            case .content(let remaining, let padding):
                let take = min(remaining, rest.count)
                try sink.content(rest.prefix(take))
                rest = rest.dropFirst(take)
                position += take
                if take == remaining {
                    try sink.end()
                    state = padding > 0 ? .padding(padding) : .header
                } else {
                    state = .content(remaining: remaining - take, padding: padding)
                }
            case .padding(let remaining):
                let take = min(remaining, rest.count)
                rest = rest.dropFirst(take)
                position += take
                state = take == remaining ? .header : .padding(remaining - take)
            case .trailer(let remaining):
                let take = min(remaining, rest.count)
                guard rest.prefix(take).allSatisfy({ $0 == 0 }) else { throw VaultError.badArchive }
                rest = rest.dropFirst(take)
                position += take
                state = take == remaining ? .ended : .trailer(remaining - take)
            case .ended:
                throw VaultError.badArchive
            }
        }
    }

    mutating func finish(into sink: any VaultArchiveSink) throws {
        guard sizeFits, case .ended = state, position == archiveSize else { throw VaultError.badArchive }
        let slash = VaultArchive.slash
        for key in kinds.keys {
            let parts = key.split(separator: slash, omittingEmptySubsequences: false)
            for depth in 1 ..< parts.count where kinds[Array(parts[..<depth].joined(separator: [slash]))] == false {
                throw VaultError.badArchive
            }
        }
        try sink.finish()
    }

    private mutating func headerBlock(into sink: any VaultArchiveSink) throws {
        let block = [UInt8](self.block)
        let start = position - VaultArchive.blockSize
        if block.allSatisfy({ $0 == 0 }) {
            guard start + 2 * VaultArchive.blockSize == archiveSize else { throw VaultError.badArchive }
            state = .trailer(VaultArchive.blockSize)
            return
        }
        guard block[257 ..< 263].elementsEqual("ustar\0".utf8), block[263 ..< 265].elementsEqual("00".utf8) else {
            throw VaultError.badArchive
        }
        let checksum = try VaultArchive.parseOctal(block[148 ..< 156], digits: 6, terminator: [0, 0x20])
        let computed = block[..<148].reduce(8 * 0x20) { $0 + Int($1) } + block[156...].reduce(0) { $0 + Int($1) }
        guard checksum == computed else { throw VaultError.badArchive }
        let isDirectory: Bool
        switch block[156] {
        case UInt8(ascii: "0"): isDirectory = false
        case UInt8(ascii: "5"): isDirectory = true
        default: throw VaultError.badArchive
        }
        let size = try VaultArchive.parseOctal(block[124 ..< 136], digits: 11, terminator: [0])
        let mtime = try VaultArchive.parseOctal(block[136 ..< 148], digits: 11, terminator: [0])
        guard !(isDirectory && size != 0) else { throw VaultError.badArchive }

        let name = VaultArchive.text(block[0 ..< 100])
        let prefix = VaultArchive.text(block[345 ..< 500])
        guard !name.isEmpty else { throw VaultError.badArchive }
        let rawPath = prefix.isEmpty ? Array(name) : Array(prefix) + [VaultArchive.slash] + Array(name)
        guard let path = String(validating: rawPath, as: UTF8.self), VaultArchive.isValidPath(rawPath, isDirectory: isDirectory)
        else { throw VaultError.badArchive }
        let key = VaultArchive.key(rawPath)
        guard kinds[key] == nil else { throw VaultError.badArchive }
        kinds[key] = isDirectory
        guard position + VaultArchive.padded(size) <= archiveSize else { throw VaultError.badArchive }

        try sink.begin(VaultEntry(path: path, isDirectory: isDirectory, mtime: mtime, size: size))
        if size == 0 {
            try sink.end()
            state = .header
        } else {
            state = .content(remaining: size, padding: VaultArchive.padded(size) - size)
        }
    }
}

// The archive bytes of what it is fed, as the writer of the spec's profile lays them out; the
// entries come from a plan, which checked them, in its order.
nonisolated final class VaultArchiveWriter: VaultArchiveSink {
    private let output: any VaultByteWriter
    private var remaining = 0
    private var padding = 0

    init(output: any VaultByteWriter) {
        self.output = output
    }

    func begin(_ entry: VaultEntry) throws {
        let path = Array(entry.path.precomposedStringWithCanonicalMapping.utf8)
        guard let (prefix, name) = VaultArchive.split(path) else { throw VaultWriteError.pathTooLong(entry.path) }
        let mtime = min(max(entry.mtime, 0), VaultArchive.maxMtime)
        try output.write(VaultArchive.headerBlock(
            name: name, prefix: prefix, isDirectory: entry.isDirectory, size: entry.size, mtime: mtime
        ))
        remaining = entry.size
        padding = VaultArchive.padded(entry.size) - entry.size
    }

    func content(_ bytes: Data) throws {
        guard bytes.count <= remaining else { throw VaultStreamError.changed }
        remaining -= bytes.count
        try output.write(bytes)
    }

    func end() throws {
        guard remaining == 0 else { throw VaultStreamError.shortRead }
        if padding > 0 { try output.write(Data(count: padding)) }
    }

    func finish() throws {
        try output.write(VaultArchive.empty)
    }
}

// The entries of a verified archive written below an empty directory, every item through
// descriptors below it and none through a link. Directories get their mtime after everything
// inside them is written, deepest first; a file's has no nanoseconds, so an edit almost always shows
// in the snapshot even within the same second.
nonisolated final class VaultExtraction: VaultArchiveSink {
    private let root: VaultDirectory
    private var file: (descriptor: VaultDescriptor, mtime: Int)?
    private var directories: [(components: [[UInt8]], mtime: Int)] = []

    init(into root: VaultDirectory) {
        self.root = root
    }

    func begin(_ entry: VaultEntry) throws {
        var parts = entry.components
        if entry.isDirectory {
            close(try root.folder(parts, creating: true))
            directories.append((parts, entry.mtime))
            return
        }
        let name = parts.removeLast()
        let folder = try root.folder(parts, creating: true)
        defer { close(folder) }
        file = (try VaultDirectory.create(named: name, in: folder), entry.mtime)
    }

    func content(_ bytes: Data) throws {
        guard let file else { throw VaultStreamError.changed }
        try file.descriptor.write(bytes)
    }

    func end() throws {
        guard let file else { return }
        defer { self.file = nil }
        try VaultDirectory.setModificationTime(file.descriptor.descriptor, file.mtime)
    }

    func finish() throws {
        for directory in directories.sorted(by: { $0.components.count > $1.components.count }) {
            let folder = try root.folder(directory.components, creating: false)
            defer { close(folder) }
            try VaultDirectory.setModificationTime(folder, directory.mtime)
        }
    }
}
