import Foundation
import Testing

// The vectors are a vendored copy of the launcher repo's canonical fixtures/vault/
// (tools/sync-vectors.sh). From xcodebuild an environment variable reaches the tests only with the
// TEST_RUNNER_ prefix: VAULT_VECTORS_DIR moves the vectors read, VAULT_LAUNCHER_DIR the launcher
// checkout that the parity check and the spec test look for; a path without a launcher in it stands
// for a standalone clone.
nonisolated enum Vectors {
    static let defaultLauncherPath = "../../Android/Launcher"

    static let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    static let vendoredVault = repoRoot.appending(path: "fixtures/vault", directoryHint: .isDirectory)

    static var vaultDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["VAULT_VECTORS_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true).standardizedFileURL
        }
        return vendoredVault
    }

    // A launcher checkout from before the vault format has no vault vectors to compare against.
    static let vaultLauncher: URL? = {
        let configured = ProcessInfo.processInfo.environment["VAULT_LAUNCHER_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        let root = configured.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? repoRoot.appending(path: defaultLauncherPath, directoryHint: .isDirectory)
        let spec = root.appending(path: "docs/vault-format.md").path
        return FileManager.default.fileExists(atPath: spec) ? root.standardizedFileURL : nil
    }()

    static func vaultSpec() throws -> String {
        let launcher = try #require(vaultLauncher)
        return try String(contentsOf: launcher.appending(path: "docs/vault-format.md"), encoding: .utf8)
    }

    static func vaultFile(_ name: String) throws -> Data {
        try Data(contentsOf: vaultDirectory.appending(path: name))
    }

    static func loadVault() throws -> VaultVectorFile {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(VaultVectorFile.self, from: vaultFile("vectors.json"))
    }

    // Parameterized tests need their arguments without throwing; a missing file yields no cases
    // here and fails VectorFileTests instead.
    static let vault = try? loadVault()
}

nonisolated extension Data {
    init(vectorHex hex: String) {
        guard let data = Data(hex: hex) else { preconditionFailure("vector hex is malformed: \(hex)") }
        self = data
    }
}

nonisolated struct VaultVectorFile: Decodable, Sendable {
    struct Password: Decodable, Sendable, CustomTestStringConvertible {
        var input, description, expected: String
        var testDescription: String { description }
    }

    struct Content: Decodable, Sendable {
        struct Repeated: Decodable, Sendable {
            var byte: String
            var count: Int
        }

        struct Counted: Decodable, Sendable {
            var count: Int
        }

        var utf8, hex: String?
        var `repeat`: Repeated?
        var sequence: Counted?

        var bytes: Data {
            switch (utf8, hex, `repeat`, sequence) {
            case (let text?, nil, nil, nil): Data(text.utf8)
            case (nil, let hex?, nil, nil): Data(vectorHex: hex)
            case (nil, nil, let run?, nil): Data(repeating: Data(vectorHex: run.byte)[0], count: run.count)
            case (nil, nil, nil, let counted?): Data((0 ..< counted.count).map { UInt8(truncatingIfNeeded: $0) })
            default: preconditionFailure("vector content needs exactly one form")
            }
        }
    }

    struct Entry: Decodable, Sendable {
        var path, type: String
        var mtime: Int
        var content: Content?

        var item: (VaultEntry, Data) {
            precondition(type == "file" || type == "dir", "positive entries are files or directories")
            let bytes = content?.bytes ?? Data()
            return (VaultEntry(path: path, isDirectory: type == "dir", mtime: mtime, size: bytes.count), bytes)
        }
    }

    struct Inputs: Decodable, Sendable {
        var password: String
        var iterations: UInt32
        var salt, vaultId, keyId: String
        var writtenAt: UInt64
        var cek, wrapNonce, noncePrefix: String
        var entries: [Entry]
    }

    struct PositiveExpected: Decodable, Sendable {
        var file, sha256, kek, header, archiveSha256: String
        var size, segments, archiveSize: Int
    }

    struct Positive: Decodable, Sendable, CustomTestStringConvertible {
        var name, description: String
        var inputs: Inputs
        var expected: PositiveExpected
        var testDescription: String { name }
    }

    struct StoredKey: Decodable, Sendable {
        var keyId, cek: String
    }

    struct Credential: Decodable, Sendable {
        var password: String?
        var storedKey: StoredKey?
    }

    // errorStreaming applies only to a reader that streams a file of unknown length; this one never does.
    struct NegativeExpected: Decodable, Sendable {
        var file, sha256, error: String
        var errorStreaming: String?
    }

    struct Negative: Decodable, Sendable, CustomTestStringConvertible {
        var name, description, base: String
        var credential: Credential
        var expected: NegativeExpected
        var testDescription: String { name }
    }

    struct EntryMutation: Decodable, Sendable {
        var kind: String
        var entries: [Entry]
    }

    struct AcceptedExpected: Decodable, Sendable {
        var file, sha256: String
    }

    struct Accepted: Decodable, Sendable, CustomTestStringConvertible {
        var name, description, base: String
        var mutation: EntryMutation
        var credential: Credential
        var expected: AcceptedExpected
        var testDescription: String { name }
    }

    var passwords: [Password]
    var positive: [Positive]
    var negative: [Negative]
    var accepted: [Accepted]
}
