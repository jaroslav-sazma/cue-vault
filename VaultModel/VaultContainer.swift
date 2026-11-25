import CommonCrypto
import CryptoKit
import Foundation
import Security

// The container of the launcher's docs/vault-format.md, format version 1. The raw values are the
// spec's category names, which the vectors use.
nonisolated enum VaultError: String, Error, Sendable {
    case notAVault = "not_a_vault"
    case unsupportedVersion = "unsupported_version"
    case badHeader = "bad_header"
    case wrongPassword = "wrong_password"
    case staleKey = "stale_key"
    case corrupt
    case badArchive = "bad_archive"
}

nonisolated enum VaultWriteError: Error, Equatable, Sendable {
    case invalidPath(String)
    case duplicatePath(String)
    case missingParent(String)
    case pathTooLong(String)
    case directoryWithContent(String)
    case unsupportedItem(String)
    case archiveEmpty
    case archiveTooLarge(Int)
    case fileTooLarge(String)
    case weakPassword
    case keyMismatch
}

nonisolated struct VaultKey: Sendable {
    var keyID: Data
    var cek: SymmetricKey
}

nonisolated struct VaultHeader: Equatable, Sendable {
    var version: UInt8 = VaultContainer.version
    var iterations: UInt32
    var salt: Data
    var vaultID: Data
    var keyID: Data
    var writtenAt: UInt64
    var wrapNonce: Data
    var wrappedCEK = Data(count: 32)
    var wrapTag = Data(count: 16)
    var noncePrefix: Data

    var bytes: Data {
        precondition(
            salt.count == 16 && vaultID.count == 16 && keyID.count == 16 && wrapNonce.count == 12
                && wrappedCEK.count == 32 && wrapTag.count == 16 && noncePrefix.count == 7,
            "a vault header field has the wrong size"
        )
        var out = Data(capacity: VaultContainer.headerSize)
        out.append(VaultContainer.magic)
        out.append(version)
        out.appendLittleEndian(iterations)
        out.append(salt)
        out.append(vaultID)
        out.append(keyID)
        out.appendLittleEndian(writtenAt)
        out.append(wrapNonce)
        out.append(wrappedCEK)
        out.append(wrapTag)
        out.append(noncePrefix)
        return out
    }

    init(
        version: UInt8 = VaultContainer.version, iterations: UInt32, salt: Data, vaultID: Data, keyID: Data,
        writtenAt: UInt64, wrapNonce: Data, wrappedCEK: Data = Data(count: 32), wrapTag: Data = Data(count: 16),
        noncePrefix: Data
    ) {
        self.version = version
        self.iterations = iterations
        self.salt = salt
        self.vaultID = vaultID
        self.keyID = keyID
        self.writtenAt = writtenAt
        self.wrapNonce = wrapNonce
        self.wrappedCEK = wrappedCEK
        self.wrapTag = wrapTag
        self.noncePrefix = noncePrefix
    }

    private init(fields data: Data) {
        let data = Data(data.prefix(VaultContainer.headerSize))
        func field(_ offset: Int, _ count: Int) -> Data { Data(data[offset ..< offset + count]) }
        version = data[8]
        iterations = data.littleEndian(at: 9)
        salt = field(13, 16)
        vaultID = field(29, 16)
        keyID = field(45, 16)
        writtenAt = data.littleEndian(at: 61)
        wrapNonce = field(69, 12)
        wrappedCEK = field(81, 32)
        wrapTag = field(113, 16)
        noncePrefix = field(129, 7)
    }

    // Steps 1–5 of the spec's "Opening a vault": everything that needs no key, in its order, from
    // the file's first headerSize bytes (fewer if it is shorter) and its length.
    static func parse(_ head: Data, fileSize: Int) throws(VaultError) -> VaultHeader {
        let header = try peek(head)
        guard VaultContainer.segmentCount(payloadSize: fileSize - VaultContainer.headerSize) != nil else {
            throw .badHeader
        }
        return header
    }

    static func parse(_ input: some VaultRandomInput) throws -> (header: VaultHeader, head: Data) {
        let head = try input.read(at: 0, count: min(input.size, VaultContainer.headerSize))
        return (try parse(head, fileSize: input.size), head)
    }

    // What the header alone tells, from the first headerSize bytes of a file; the payload's length is
    // not checked.
    static func peek(_ prefix: Data) throws(VaultError) -> VaultHeader {
        let magic = VaultContainer.magic
        guard prefix.count >= magic.count, prefix.prefix(magic.count).elementsEqual(magic) else { throw .notAVault }
        if prefix.count > magic.count, prefix[prefix.startIndex + magic.count] != VaultContainer.version {
            throw .unsupportedVersion
        }
        guard prefix.count >= VaultContainer.headerSize else { throw .badHeader }
        let header = VaultHeader(fields: prefix)
        guard VaultContainer.readableIterations.contains(header.iterations) else { throw .badHeader }
        return header
    }
}

nonisolated struct VaultSealInputs: Sendable {
    var iterations: UInt32
    var salt: Data
    var vaultID: Data
    var keyID: Data
    var writtenAt: UInt64
    var cek: SymmetricKey
    var wrapNonce: Data
    var noncePrefix: Data
}

// A container whose every segment authenticated and whose archive keeps to the profile.
nonisolated struct OpenedVault: Sendable {
    var header: VaultHeader
    var key: VaultKey
    var fileSize: Int
    var containerHash: Data
    var archiveSize: Int
}

nonisolated struct SealedVault: Sendable {
    var header: VaultHeader
    var key: VaultKey
    var containerHash: Data
    var size: Int
}

// Seals what is written to it segment by segment: a full segment waits until more comes, as only
// the last one carries the last flag. It holds one segment at most.
nonisolated final class VaultSealer: VaultByteWriter {
    private let headerBytes: Data
    private let noncePrefix: Data
    private let cek: SymmetricKey
    private let output: any VaultByteWriter
    private var buffer = Data(capacity: VaultContainer.segmentSize)
    private var index = 0
    private var total = 0
    private var hasher = SHA256()

    init(header: VaultHeader, cek: SymmetricKey, output: any VaultByteWriter) throws {
        headerBytes = header.bytes
        noncePrefix = header.noncePrefix
        self.cek = cek
        self.output = output
        try emit(headerBytes)
    }

    func write(_ bytes: Data) throws {
        total += bytes.count
        guard total <= VaultContainer.largestArchive else { throw VaultWriteError.archiveTooLarge(total) }
        var rest = bytes[...]
        while !rest.isEmpty {
            if buffer.count == VaultContainer.segmentSize {
                try seal(last: false)
            }
            let take = min(VaultContainer.segmentSize - buffer.count, rest.count)
            buffer.append(contentsOf: rest.prefix(take))
            rest = rest.dropFirst(take)
        }
    }

    func finish() throws -> (containerHash: Data, size: Int) {
        guard total > 0 else { throw VaultWriteError.archiveEmpty }
        try seal(last: true)
        return (Data(hasher.finalize()), VaultContainer.fileSize(archiveSize: total))
    }

    private func seal(last: Bool) throws {
        let nonce = VaultContainer.segmentNonce(prefix: noncePrefix, index: index, last: last)
        let box = VaultContainer.gcmSeal(buffer, key: cek, nonce: nonce, aad: headerBytes)
        buffer.removeAll(keepingCapacity: true)
        index += 1
        try emit(box.ciphertext + box.tag)
    }

    private func emit(_ bytes: Data) throws {
        hasher.update(data: bytes)
        try output.write(bytes)
    }
}

nonisolated enum VaultContainer {
    static let magic = Data("CUEVAULT".utf8)
    static let version: UInt8 = 1
    static let headerSize = 136
    static let wrapAADSize = 61
    static let keySize = 32
    static let tagSize = 16
    static let segmentSize = 65_536
    static let sealedSegmentSize = segmentSize + tagSize
    // The segment index is a u32 in the nonce.
    static let maxSegments = 1 << 32
    static let largestArchive = maxSegments * segmentSize
    static let writeIterations: UInt32 = 600_000
    static let readableIterations: ClosedRange<UInt32> = 100_000 ... 10_000_000

    static func segmentCount(payloadSize: Int) -> Int? {
        let n = payloadSize / sealedSegmentSize + (payloadSize % sealedSegmentSize == 0 ? 0 : 1)
        guard n >= 1, n <= maxSegments, payloadSize - (n - 1) * sealedSegmentSize >= tagSize + 1 else { return nil }
        return n
    }

    static func fileSize(archiveSize: Int) -> Int {
        headerSize + archiveSize + (archiveSize + segmentSize - 1) / segmentSize * tagSize
    }

    static func kek(password: String, salt: Data, iterations: UInt32) -> SymmetricKey {
        kek(passwordBytes: VaultPassword.canonicalBytes(password), salt: salt, iterations: iterations)
    }

    static func kek(passwordBytes: Data, salt: Data, iterations: UInt32) -> SymmetricKey {
        // A trailing NUL keeps the pointer valid for an empty password; the length excludes it.
        var password = [CChar](unsafeUninitializedCapacity: passwordBytes.count + 1) { buffer, count in
            for (index, byte) in passwordBytes.enumerated() { buffer[index] = CChar(bitPattern: byte) }
            buffer[passwordBytes.count] = 0
            count = passwordBytes.count + 1
        }
        var derived = [UInt8](repeating: 0, count: keySize)
        defer {
            password.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
            derived.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        }
        let salt = [UInt8](salt)
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), password, passwordBytes.count, salt, salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations, &derived, derived.count
        )
        precondition(status == kCCSuccess, "PBKDF2 failed with \(status)")
        return SymmetricKey(data: derived)
    }

    static func segmentNonce(prefix: Data, index: Int, last: Bool) -> Data {
        var nonce = prefix
        nonce.appendLittleEndian(UInt32(index))
        nonce.append(last ? 1 : 0)
        return nonce
    }

    // The whole container from explicit inputs; every random value and the clock come from the
    // caller, the archive from `archive`, which writes it into the sealer.
    static func seal(
        kek: SymmetricKey, inputs: VaultSealInputs, to output: any VaultByteWriter,
        archive: (any VaultByteWriter) throws -> Void
    ) throws -> (header: VaultHeader, containerHash: Data, size: Int) {
        precondition(readableIterations.contains(inputs.iterations), "iterations outside the readable range")
        var header = VaultHeader(
            iterations: inputs.iterations, salt: inputs.salt, vaultID: inputs.vaultID, keyID: inputs.keyID,
            writtenAt: inputs.writtenAt, wrapNonce: inputs.wrapNonce, noncePrefix: inputs.noncePrefix
        )
        wrap(inputs.cek, under: kek, into: &header)
        let sealed = try sealPayload(cek: inputs.cek, header: header, to: output, archive: archive)
        return (header, sealed.containerHash, sealed.size)
    }

    static func wrap(_ cek: SymmetricKey, under kek: SymmetricKey, into header: inout VaultHeader) {
        let aad = header.bytes.prefix(wrapAADSize)
        let box = cek.withUnsafeBytes { gcmSeal($0, key: kek, nonce: header.wrapNonce, aad: aad) }
        header.wrappedCEK = box.ciphertext
        header.wrapTag = box.tag
    }

    static func sealPayload(
        cek: SymmetricKey, header: VaultHeader, to output: any VaultByteWriter, archive: (any VaultByteWriter) throws -> Void
    ) throws -> (containerHash: Data, size: Int) {
        let sealer = try VaultSealer(header: header, cek: cek, output: output)
        try archive(sealer)
        return try sealer.finish()
    }

    static func gcmSeal(
        _ plaintext: some DataProtocol, key: SymmetricKey, nonce: Data, aad: some DataProtocol
    ) -> AES.GCM.SealedBox {
        do {
            return try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
        } catch {
            preconditionFailure("AES-GCM refused a well-formed seal: \(error)")
        }
    }

    static func archiveSize(fileSize: Int) -> Int? {
        segmentCount(payloadSize: fileSize - headerSize).map { fileSize - headerSize - $0 * tagSize }
    }

    // The content key from the master password: the header's wrap authenticates it, so a wrong
    // password fails here, before any segment is read.
    static func unwrap(_ header: VaultHeader, password: String) throws(VaultError) -> VaultKey {
        let kek = kek(password: password, salt: header.salt, iterations: header.iterations)
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: header.wrapNonce), ciphertext: header.wrappedCEK, tag: header.wrapTag
            )
            var unwrapped = try AES.GCM.open(box, using: kek, authenticating: header.bytes.prefix(wrapAADSize))
            defer { unwrapped.resetBytes(in: unwrapped.indices) }
            return VaultKey(keyID: header.keyID, cek: SymmetricKey(data: unwrapped))
        } catch {
            throw .wrongPassword
        }
    }

    static func open(_ input: some VaultRandomInput, password: String) throws -> OpenedVault {
        let (header, _) = try VaultHeader.parse(input)
        return try verify(input, header: header, key: try unwrap(header, password: password))
    }

    static func open(_ input: some VaultRandomInput, key: VaultKey) throws -> OpenedVault {
        let (header, _) = try VaultHeader.parse(input)
        guard key.keyID == header.keyID else { throw VaultError.staleKey }
        return try verify(input, header: header, key: key)
    }

    // Whether the key opens the first segment: a stored key of the right key_id that does not is
    // damaged, which the master password mends.
    static func opens(_ input: some VaultRandomInput, header: VaultHeader, key: VaultKey) -> Bool {
        guard key.keyID == header.keyID, let n = segmentCount(payloadSize: input.size - headerSize),
              let sealed = try? input.read(at: headerSize, count: min(sealedSegmentSize, input.size - headerSize))
        else { return false }
        return (try? openSegment(sealed, header: header, headerBytes: header.bytes, key: key.cek, index: 0, last: n == 1)) != nil
    }

    // Every segment verifies before the archive's verdict counts, so a damaged segment wins over a
    // broken archive, as the spec requires: once the archive breaks, the rest is still decrypted.
    private static func verify(_ input: some VaultRandomInput, header: VaultHeader, key: VaultKey) throws -> OpenedVault {
        guard let archiveSize = archiveSize(fileSize: input.size) else { throw VaultError.badHeader }
        let check = VaultArchiveCheck()
        var parser = VaultArchiveParser(archiveSize: archiveSize)
        var broken = false
        let containerHash = try segments(of: input, header: header, key: key.cek) { plain in
            guard !broken else { return }
            do {
                try parser.feed(plain, into: check)
            } catch {
                broken = true
            }
        }
        guard !broken else { throw VaultError.badArchive }
        try parser.finish(into: check)
        return OpenedVault(header: header, key: key, fileSize: input.size, containerHash: containerHash, archiveSize: archiveSize)
    }

    // The archive into `sink` in one pass, each segment authenticated before its content reaches it:
    // a failure part way leaves the sink with what came before, which the caller throws away.
    static func unpack(_ input: some VaultRandomInput, header: VaultHeader, key: VaultKey, into sink: any VaultArchiveSink) throws {
        guard key.keyID == header.keyID else { throw VaultError.staleKey }
        guard let archiveSize = archiveSize(fileSize: input.size) else { throw VaultError.badHeader }
        var parser = VaultArchiveParser(archiveSize: archiveSize)
        _ = try segments(of: input, header: header, key: key.cek) { try parser.feed($0, into: sink) }
        try parser.finish(into: sink)
    }

    // The plaintext archive as it is, in one pass, for sealing under another key.
    static func decrypt(_ input: some VaultRandomInput, header: VaultHeader, key: VaultKey, to output: any VaultByteWriter) throws {
        guard key.keyID == header.keyID else { throw VaultError.staleKey }
        _ = try segments(of: input, header: header, key: key.cek) { try output.write($0) }
    }

    // One sealed segment read and one decrypted at a time; returns the SHA-256 of the whole file.
    private static func segments(
        of input: some VaultRandomInput, header: VaultHeader, key: SymmetricKey, each: (Data) throws -> Void
    ) throws -> Data {
        guard let n = segmentCount(payloadSize: input.size - headerSize) else { throw VaultError.badHeader }
        let headerBytes = header.bytes
        var hasher = SHA256()
        hasher.update(data: headerBytes)
        for index in 0 ..< n {
            let start = headerSize + index * sealedSegmentSize
            let sealed = try input.read(at: start, count: min(sealedSegmentSize, input.size - start))
            hasher.update(data: sealed)
            try each(try openSegment(sealed, header: header, headerBytes: headerBytes, key: key, index: index, last: index == n - 1))
        }
        return Data(hasher.finalize())
    }

    private static func openSegment(
        _ sealed: Data, header: VaultHeader, headerBytes: Data, key: SymmetricKey, index: Int, last: Bool
    ) throws(VaultError) -> Data {
        let nonce = segmentNonce(prefix: header.noncePrefix, index: index, last: last)
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: nonce), ciphertext: sealed.dropLast(tagSize), tag: sealed.suffix(tagSize)
            )
            return try AES.GCM.open(box, using: key, authenticating: headerBytes)
        } catch {
            throw .corrupt
        }
    }
}

// What `open` feeds its archive check: nothing is kept.
private nonisolated final class VaultArchiveCheck: VaultArchiveSink {
    func begin(_ entry: VaultEntry) {}
    func content(_ bytes: Data) {}
    func end() {}
    func finish() {}
}

nonisolated enum VaultPassword {
    static let minLength = 8

    static func canonicalBytes(_ password: String) -> Data {
        Data(password.precomposedStringWithCanonicalMapping.utf8)
    }

    // Code points, not Characters: the spec's minimum counts Unicode scalars. An unassigned code point
    // may normalize differently in an implementation that knows a later Unicode version.
    static func isAcceptableNew(_ password: String) -> Bool {
        password.precomposedStringWithCanonicalMapping.unicodeScalars.count >= minLength
            && !password.unicodeScalars.contains { $0.properties.generalCategory == .unassigned }
    }
}

// The three writes of the spec's "Writing a vault", each sealed straight into `output` from what
// `archive` writes. Randomness and the clock are injected so tests can reproduce the vectors; create
// draws vault_id, CEK, key_id, salt, wrap_nonce and nonce_prefix in that order, changePassword the
// same without vault_id, save only nonce_prefix.
nonisolated struct VaultWriter: Sendable {
    var iterations: UInt32 = VaultContainer.writeIterations
    var random: @Sendable (Int) -> Data = VaultWriter.systemRandom
    var now: @Sendable () -> Date = { Date() }

    static func systemRandom(_ count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed with \(status)")
        return data
    }

    private var writtenAt: UInt64 {
        UInt64(max(0, now().timeIntervalSince1970.rounded(.down)))
    }

    func create(password: String, to output: any VaultByteWriter) throws -> SealedVault {
        let vaultID = random(16)
        return try newKey(vaultID: vaultID, password: password, to: output) { try $0.write(VaultArchive.empty) }
    }

    func changePassword(
        of header: VaultHeader, to password: String, output: any VaultByteWriter, archive: (any VaultByteWriter) throws -> Void
    ) throws -> SealedVault {
        try newKey(vaultID: header.vaultID, password: password, to: output, archive: archive)
    }

    func save(
        over previous: VaultHeader, key: VaultKey, to output: any VaultByteWriter, archive: (any VaultByteWriter) throws -> Void
    ) throws -> SealedVault {
        guard key.keyID == previous.keyID else { throw VaultWriteError.keyMismatch }
        var header = previous
        header.writtenAt = writtenAt
        header.noncePrefix = random(7)
        let sealed = try VaultContainer.sealPayload(cek: key.cek, header: header, to: output, archive: archive)
        return SealedVault(header: header, key: key, containerHash: sealed.containerHash, size: sealed.size)
    }

    private func newKey(
        vaultID: Data, password: String, to output: any VaultByteWriter, archive: (any VaultByteWriter) throws -> Void
    ) throws -> SealedVault {
        guard VaultPassword.isAcceptableNew(password) else { throw VaultWriteError.weakPassword }
        var cekBytes = random(VaultContainer.keySize)
        let cek = SymmetricKey(data: cekBytes)
        cekBytes.resetBytes(in: cekBytes.indices)
        let keyID = random(16)
        let salt = random(16)
        let inputs = VaultSealInputs(
            iterations: iterations, salt: salt, vaultID: vaultID, keyID: keyID, writtenAt: writtenAt, cek: cek,
            wrapNonce: random(12), noncePrefix: random(7)
        )
        let kek = VaultContainer.kek(password: password, salt: salt, iterations: iterations)
        let sealed = try VaultContainer.seal(kek: kek, inputs: inputs, to: output, archive: archive)
        return SealedVault(
            header: sealed.header, key: VaultKey(keyID: keyID, cek: cek), containerHash: sealed.containerHash, size: sealed.size
        )
    }
}

private nonisolated extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    func littleEndian<T: FixedWidthInteger>(at offset: Int) -> T {
        var value: T = 0
        for index in (0 ..< MemoryLayout<T>.size).reversed() {
            value = value << 8 | T(self[startIndex + offset + index])
        }
        return value
    }
}
