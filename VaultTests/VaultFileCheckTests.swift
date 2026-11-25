import Foundation
import Testing

@Suite("The vault file gone behind the app")
struct VaultFileCheckTests {
    let home = "/Users/someone"
    let drive = "/Users/someone/Library/CloudStorage/GoogleDrive-someone@example.com"

    @Test("a file in Google Drive belongs to its account's folder, one elsewhere in CloudStorage or on a volume to theirs")
    func places() {
        #expect(VaultFilePlace.of(drive + "/My Drive/vault.cuevault", home: home) == VaultFilePlace(root: drive, googleDrive: true))
        #expect(VaultFilePlace.of(drive + "/My Drive/vault.cuevault", home: home + "/") == VaultFilePlace(root: drive, googleDrive: true))
        let dropbox = "/Users/someone/Library/CloudStorage/Dropbox"
        #expect(VaultFilePlace.of(dropbox + "/Keys/vault.cuevault", home: home) == VaultFilePlace(root: dropbox, googleDrive: false))
        #expect(VaultFilePlace.of("/Volumes/Stick/vault.cuevault", home: home) == VaultFilePlace(root: "/Volumes/Stick", googleDrive: false))
    }

    @Test("a file anywhere else, or a path that is only a place's root, has no place to be away")
    func noPlace() {
        #expect(VaultFilePlace.of("/Users/someone/Documents/vault.cuevault", home: home) == nil)
        #expect(VaultFilePlace.of("/Users/other/Library/CloudStorage/GoogleDrive-x/My Drive/vault.cuevault", home: home) == nil)
        #expect(VaultFilePlace.of(drive, home: home) == nil)
        #expect(VaultFilePlace.of("/Volumes/Stick", home: home) == nil)
        #expect(VaultFilePlace.of("/Volumes", home: home) == nil)
    }

    @Test("a place is away when its root is missing, unreadable or holds only hidden items")
    func away() {
        #expect(VaultFilePlace.isAway(entries: nil))
        #expect(VaultFilePlace.isAway(entries: []))
        #expect(VaultFilePlace.isAway(entries: [".DS_Store", ".shortcut-targets-by-id", ".file-revisions-by-id"]))
        #expect(!VaultFilePlace.isAway(entries: ["My Drive"]))
        #expect(!VaultFilePlace.isAway(entries: [".DS_Store", "Můj disk"]))
    }

    // The alerts a run of checks raises, each with whether the vault was unlocked.
    private func alerts(_ checks: [(VaultFileCheck, Bool)], shownFirst: VaultFileCheck? = nil) -> [VaultFileAlert?] {
        var alerts = VaultFileAlerts()
        if let shownFirst { alerts.shown(shownFirst) }
        return checks.map { alerts.next($0.0, unlocked: $0.1) }
    }

    @Test("a gone file raises one alert per detection, again only after it was found in between")
    func oncePerDetection() {
        let raised = alerts([(.present, false), (.missing, false), (.missing, false), (.missing, false), (.present, false), (.missing, false)])
        #expect(raised == [nil, .gone, nil, nil, nil, .gone])
    }

    @Test("a gone file raises no alert while the vault is unlocked, and one at the first check after the lock")
    func notWhileUnlocked() {
        let raised = alerts([(.missing, true), (.missing, true), (.missing, false), (.missing, false)])
        #expect(raised == [nil, nil, .gone, nil])
    }

    @Test("a place away is said once, also while unlocked, and a file then found gone is a detection of its own")
    func placeAway() {
        let place = VaultFilePlace(root: drive, googleDrive: true)
        let raised = alerts([(.placeAway(place), true), (.placeAway(place), false), (.missing, false), (.placeAway(place), false)])
        #expect(raised == [.placeAway(place), nil, .gone, .placeAway(place)])
    }

    @Test("a misplaced file raises none, and the unlock's own prompt counts for the detection")
    func misplacedAndShown() {
        #expect(alerts([(.misplaced, false), (.misplaced, false)]) == [nil, nil])
        #expect(alerts([(.missing, false), (.present, false), (.missing, false)], shownFirst: .missing) == [nil, nil, .gone])
        #expect(alerts([(.missing, false)], shownFirst: .present) == [.gone])
    }
}
