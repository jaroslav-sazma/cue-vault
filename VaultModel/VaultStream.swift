import Darwin
import Foundation

// The pieces a vault streams through: nothing ever holds a whole archive, container or file.
// Readers hand out at most what is asked for, and every caller asks for a segment or less.
nonisolated protocol VaultByteWriter: AnyObject {
    func write(_ bytes: Data) throws
}

nonisolated protocol VaultByteReader: AnyObject {
    // Empty only at the end.
    func read(upTo count: Int) throws -> Data
}

nonisolated protocol VaultRandomInput: AnyObject {
    var size: Int { get }
    // Exactly `count` bytes, or an error.
    func read(at offset: Int, count: Int) throws -> Data
}

nonisolated enum VaultStreamError: Error, Equatable, Sendable {
    case system(Int32, String)
    // A file ended before the length it had when it was opened or listed.
    case shortRead
    // What was read a second time is not what the first pass read.
    case changed

    var message: String {
        switch self {
        case .system(let code, let what): "\(what): \(String(cString: strerror(code)))"
        case .shortRead: String(localized: "A file ended early while it was read.")
        case .changed: String(localized: "A file changed while it was read.")
        }
    }
}

// Owns the descriptor and closes it at deinit. `size` is the length fstat gave when it was made.
nonisolated final class VaultDescriptor: VaultByteWriter, VaultByteReader, VaultRandomInput {
    let descriptor: Int32
    let size: Int
    // The S_IFMT bits of st_mode.
    let type: mode_t

    init(owning descriptor: Int32) throws(VaultStreamError) {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            let code = errno
            close(descriptor)
            throw .system(code, String(localized: "A file could not be read"))
        }
        self.descriptor = descriptor
        size = Int(info.st_size)
        type = info.st_mode & S_IFMT
    }

    deinit { close(descriptor) }

    func read(at offset: Int, count: Int) throws -> Data {
        var data = Data(count: count)
        var failure: VaultStreamError?
        data.withUnsafeMutableBytes { buffer in
            var done = 0
            while done < count {
                let got = pread(descriptor, buffer.baseAddress! + done, count - done, off_t(offset + done))
                if got < 0, errno == EINTR { continue }
                if got < 0 {
                    failure = .system(errno, String(localized: "A file could not be read"))
                    return
                }
                if got == 0 {
                    failure = .shortRead
                    return
                }
                done += got
            }
        }
        if let failure { throw failure }
        return data
    }

    func read(upTo count: Int) throws -> Data {
        var data = Data(count: count)
        var got = -1
        var code: Int32 = 0
        data.withUnsafeMutableBytes { buffer in
            repeat {
                got = Darwin.read(descriptor, buffer.baseAddress!, count)
                code = errno
            } while got < 0 && code == EINTR
        }
        guard got >= 0 else { throw VaultStreamError.system(code, String(localized: "A file could not be read")) }
        data.count = got
        return data
    }

    func write(_ bytes: Data) throws {
        var failure: Int32 = 0
        bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    failure = errno
                    return
                }
                offset += written
            }
        }
        if failure != 0 { throw VaultStreamError.system(failure, String(localized: "A file could not be written")) }
    }

    func sync() -> VaultFlush {
        VaultFlush.run(
            full: { VaultFlush.code { fcntl(descriptor, F_FULLFSYNC) } },
            plain: { VaultFlush.code { fsync(descriptor) } }
        )
    }
}

// How a flush to the disk ended. F_FULLFSYNC is fsync plus the drive writing out its cache, which
// fsync alone does not ask of it. Only APFS, HFS+, FAT and UDF know it and no errno is documented for
// the others, so only one that says the data did not get there fails by itself, and fsync answers
// for every other.
nonisolated struct VaultFlush: Equatable, Sendable {
    // 0 or the errno.
    var code: Int32
    // The errno of F_FULLFSYNC where fsync answered for it, else 0.
    var refused: Int32 = 0

    static func run(full: () -> Int32, plain: () -> Int32) -> VaultFlush {
        let code = full()
        if code == 0 || isWriteFailure(code) { return VaultFlush(code: code) }
        return VaultFlush(code: plain(), refused: code)
    }

    static func isWriteFailure(_ code: Int32) -> Bool {
        code == EIO || code == ENOSPC || code == EDQUOT
    }

    // 0 or the errno of a call that returns -1 when it fails, made again while a signal interrupts it.
    static func code(of call: () -> Int32) -> Int32 {
        while true {
            if call() != -1 { return 0 }
            let code = errno
            if code != EINTR { return code }
        }
    }
}
