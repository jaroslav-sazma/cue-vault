import CryptoKit
import Foundation
import LocalAuthentication
import Security
import os

nonisolated enum VaultKeyRead: Sendable {
    case found(VaultKey)
    case missing
    case cancelled
    case failed(OSStatus)
}

nonisolated protocol VaultKeyStore: Sendable {
    func read(vaultID: Data, reason: String) -> VaultKeyRead
    func store(_ key: VaultKey, vaultID: Data)
    func delete(vaultID: Data)
}

nonisolated enum VaultKeyStores {
    // A Debug build is signed ad hoc and cannot claim keychain-access-groups, without which the
    // data protection keychain refuses every item; it unlocks with the master password every time.
    static func make() -> VaultKeyStore? {
        #if DEBUG
        nil
        #else
        VaultKeychain()
        #endif
    }
}

// The data protection keychain, item per vault: account = vault_id in hex, data = key_id ‖ CEK.
// Reading it makes the system ask for Touch ID or the Mac's password (.userPresence).
nonisolated struct VaultKeychain: VaultKeyStore {
    private static let service = "app.cue.vault"
    private let log = Logger(subsystem: "app.cue.vault", category: "vault")

    private func query(_ vaultID: Data) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecAttrService: Self.service, kSecAttrAccount: vaultID.hex,
            kSecUseDataProtectionKeychain: true,
        ]
    }

    func read(vaultID: Data, reason: String) -> VaultKeyRead {
        let context = LAContext()
        context.localizedReason = reason
        var query = query(vaultID)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        query[kSecUseAuthenticationContext] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, data.count == 16 + VaultContainer.keySize else {
                log.error("vault key item has an unexpected size")
                return .failed(errSecDecode)
            }
            var cek = Data(data.suffix(VaultContainer.keySize))
            defer { cek.resetBytes(in: cek.indices) }
            return .found(VaultKey(keyID: Data(data.prefix(16)), cek: SymmetricKey(data: cek)))
        case errSecItemNotFound:
            return .missing
        case errSecUserCanceled:
            return .cancelled
        default:
            log.error("vault key read failed: \(status)")
            return .failed(status)
        }
    }

    // Never fatal: without a stored key the next unlock asks for the master password.
    func store(_ key: VaultKey, vaultID: Data) {
        delete(vaultID: vaultID)
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .userPresence, &error
        ) else {
            log.error("vault key access control failed: \(error!.takeRetainedValue().localizedDescription, privacy: .public)")
            return
        }
        var secret = key.cek.withUnsafeBytes { key.keyID + Data($0) }
        let status = add(secret, access: access, vaultID: vaultID)
        // Best effort: the keychain's own copies are out of reach.
        secret.resetBytes(in: secret.indices)
        if status == errSecSuccess {
            log.info("vault key stored")
        } else {
            log.error("vault key store failed: \(status)")
        }
    }

    private func add(_ secret: Data, access: SecAccessControl, vaultID: Data) -> OSStatus {
        var item = query(vaultID)
        item[kSecAttrAccessControl] = access
        item[kSecAttrLabel] = "Cue Vault"
        item[kSecValueData] = secret
        return SecItemAdd(item as CFDictionary, nil)
    }

    func delete(vaultID: Data) {
        let status = SecItemDelete(query(vaultID) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            log.error("vault key delete failed: \(status)")
        }
    }
}
