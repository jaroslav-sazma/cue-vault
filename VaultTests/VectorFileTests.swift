import Foundation
import Testing

@Suite("Vector files")
struct VectorFileTests {
    @Test("the vault vector file loads, is non-empty and every file it names is there")
    func filesLoad() throws {
        let vault = try Vectors.loadVault()
        #expect(!vault.passwords.isEmpty && !vault.positive.isEmpty && !vault.negative.isEmpty)
        for name in Set(vault.positive.map(\.expected.file) + vault.negative.map(\.expected.file)) {
            let path = Vectors.vaultDirectory.appending(path: name).path
            #expect(FileManager.default.fileExists(atPath: path), "fixtures/vault/\(name) is missing")
        }
    }

    @Test("the vendored vault vectors are byte for byte the launcher's, when a launcher checkout with them is beside this repo")
    func vendoredVaultParity() throws {
        let local = try Self.vectors(in: Vectors.vendoredVault, extensions: [".json", ".cuevault"])
        #expect(local["vectors.json"] != nil)
        guard let launcher = Vectors.vaultLauncher else { return }
        let canonical = try Self.vectors(
            in: launcher.appending(path: "fixtures/vault", directoryHint: .isDirectory), extensions: [".json", ".cuevault"]
        )
        #expect(Set(local.keys) == Set(canonical.keys), "the vault vector sets differ; run tools/sync-vectors.sh")
        for (name, bytes) in canonical where local[name] != nil {
            #expect(local[name] == bytes, "fixtures/vault/\(name) differs from the launcher's; run tools/sync-vectors.sh")
        }
    }

    // The launcher's directory also holds its README, which the copy here leaves out.
    private static func vectors(in directory: URL, extensions: [String]) throws -> [String: Data] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { name in !name.hasPrefix(".") && extensions.contains { name.hasSuffix($0) } }
        return try Dictionary(uniqueKeysWithValues: names.map { ($0, try Data(contentsOf: directory.appending(path: $0))) })
    }
}
