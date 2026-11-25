import Foundation

// The place a vault file is kept in, as far as its absence goes: under a File Provider domain's
// folder in ~/Library/CloudStorage, or on a volume under /Volumes, a root that is missing or empty
// means the place is away — Google Drive not running or signed out, a disk not connected — rather
// than the file gone.
nonisolated struct VaultFilePlace: Equatable, Sendable {
    var root: String
    var googleDrive: Bool

    static func of(_ path: String, home: String) -> VaultFilePlace? {
        let storage = (home.hasSuffix("/") ? home : home + "/") + VaultDriveFolder.cloudStorage + "/"
        if let domain = firstComponent(of: path, under: storage) {
            return VaultFilePlace(root: storage + domain, googleDrive: domain.hasPrefix(VaultDriveFolder.accountPrefix))
        }
        if let volume = firstComponent(of: path, under: "/Volumes/") {
            return VaultFilePlace(root: "/Volumes/" + volume, googleDrive: false)
        }
        return nil
    }

    // `entries` are the root's names, nil when it cannot be listed. Hidden ones do not count: Google
    // Drive keeps some in an account's folder.
    static func isAway(entries: [String]?) -> Bool {
        guard let entries else { return true }
        return !entries.contains { !$0.hasPrefix(".") }
    }

    // Only a root with something beneath it in the path: the file sits inside the place.
    private static func firstComponent(of path: String, under prefix: String) -> String? {
        guard path.hasPrefix(prefix) else { return nil }
        let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        return String(parts[0])
    }
}

// What the cheap check at a start or an activation makes of the vault file. It reads only where the
// bookmark and the path lead, never the file's content, so nothing is downloaded.
nonisolated enum VaultFileCheck: Equatable, Sendable {
    case present
    // In the session folder, where a vault file never lives.
    case misplaced
    case missing
    case placeAway(VaultFilePlace)
}

nonisolated enum VaultFileAlert: Equatable, Sendable {
    // Locate Vault…, Remove from Cue Vault… and Not Now.
    case gone
    // Locate Vault… and Not Now: a vault only out of reach is never offered for removal.
    case placeAway(VaultFilePlace)
}

// One alert per detection: shown when the file goes missing or its place away, again only once it
// was found in between or the other case came up. A gone file raises none while the vault is
// unlocked, as its lock saves into the Unsaved folder and the window shows the state; it is raised
// at the first check after the lock.
nonisolated struct VaultFileAlerts: Equatable, Sendable {
    private var alerted: VaultFileCheck?

    mutating func next(_ check: VaultFileCheck, unlocked: Bool) -> VaultFileAlert? {
        switch check {
        case .present:
            alerted = nil
            return nil
        case .misplaced:
            return nil
        case .missing:
            guard !unlocked, alerted != check else { return nil }
            alerted = check
            return .gone
        case .placeAway(let place):
            guard alerted != check else { return nil }
            alerted = check
            return .placeAway(place)
        }
    }

    // The unlock's own prompt to locate the file counts for this detection.
    mutating func shown(_ check: VaultFileCheck) {
        if check != .present, check != .misplaced { alerted = check }
    }
}
