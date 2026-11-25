import Foundation
import Testing

private nonisolated let idle = VaultLifetime.State(started: true)

private nonisolated func idleBut(_ change: (inout VaultLifetime.State) -> Void) -> VaultLifetime.State {
    var state = idle
    change(&state)
    return state
}

@Suite("App lifetime")
struct VaultLifetimeTests {
    @Test("a shown window keeps the app running whatever the vault does", arguments: [
        idle, idleBut { $0.unlocked = true }, idleBut { $0.busy = true }, idleBut { $0.unseenNotice = true },
        VaultLifetime.State(),
    ])
    func windowShown(_ state: VaultLifetime.State) {
        #expect(VaultLifetime.verdict(state, windowShown: true) == .stay)
    }

    @Test("with no window, a locked or not set up vault quits the app")
    func idleQuits() {
        #expect(VaultLifetime.verdict(idle, windowShown: false) == .quit)
    }

    @Test("with no window, an unlocked vault, an operation, a prompt or a flow keeps it running", arguments: [
        idleBut { $0.unlocked = true }, idleBut { $0.busy = true }, idleBut { $0.asking = true },
        idleBut { $0.interacting = true },
    ])
    func reasonsToStay(_ state: VaultLifetime.State) {
        #expect(VaultLifetime.verdict(state, windowShown: false) == .stay)
    }

    @Test("nothing quits before the first status is known and the window was shown once")
    func notStarted() {
        #expect(VaultLifetime.verdict(VaultLifetime.State(), windowShown: false) == .stay)
    }

    @Test("a visible window, or one on screen when the app was hidden, counts as shown")
    func shownWindow() {
        #expect(VaultLifetime.windowShown(visible: true, hidden: false, hiddenWithWindow: false))
        #expect(VaultLifetime.windowShown(visible: false, hidden: true, hiddenWithWindow: true))
        #expect(!VaultLifetime.windowShown(visible: false, hidden: false, hiddenWithWindow: false))
        #expect(!VaultLifetime.windowShown(visible: false, hidden: false, hiddenWithWindow: true))
    }

    @Test("an app hidden with no window quits once the vault locks")
    func hiddenWithoutWindow() {
        let shown = VaultLifetime.windowShown(visible: false, hidden: true, hiddenWithWindow: false)
        #expect(!shown)
        #expect(VaultLifetime.verdict(idle, windowShown: shown) == .quit)
        #expect(VaultLifetime.verdict(idleBut { $0.unlocked = true }, windowShown: shown) == .stay)
        #expect(VaultLifetime.verdict(idleBut { $0.unseenNotice = true }, windowShown: shown) == .showWindow)
    }

    @Test("a notice the window has not shown brings the window back rather than quitting", arguments: [
        idleBut { $0.unseenNotice = true }, idleBut { $0.unseenNotice = true; $0.unlocked = true },
        idleBut { $0.unseenNotice = true; $0.busy = true },
    ])
    func unseenNotice(_ state: VaultLifetime.State) {
        #expect(VaultLifetime.verdict(state, windowShown: false) == .showWindow)
    }
}

private nonisolated func code(_ text: String) -> OSType {
    text.utf8.reduce(0) { $0 << 8 | OSType($1) }
}

@Suite("Quit at a logout")
struct VaultPowerOffTests {
    @Test("the quit event's reason marks a logout, a restart or a shutdown", arguments: ["logo", "rlgo", "rrst", "rsdn", "rest", "shut"])
    func powerOffReason(_ reason: String) {
        #expect(VaultPowerOff().isPowerOff(reasons: [code(reason), 0]))
    }

    @Test("a quit with no reason, or another one, is the user's own")
    func userQuit() {
        #expect(!VaultPowerOff().isPowerOff(reasons: []))
        #expect(!VaultPowerOff().isPowerOff(reasons: nil))
        #expect(!VaultPowerOff().isPowerOff(reasons: [code("quit"), code("enum")]))
    }

    @Test("an announced logout counts while its quit carries no readable reason")
    func announced() {
        var powerOff = VaultPowerOff()
        powerOff.announce()
        #expect(powerOff.isPowerOff(reasons: []))
        #expect(powerOff.isPowerOff(reasons: [0, 0]))
    }

    @Test("a readable reason decides over an announcement, and a quit with no Apple event is the user's own")
    func reasonDecides() {
        var powerOff = VaultPowerOff()
        powerOff.announce()
        #expect(!powerOff.isPowerOff(reasons: [code("quit")]))
        #expect(!powerOff.isPowerOff(reasons: nil))
    }

    @Test("a refused quit cancels the logout, so the next quit is the user's own")
    func refusedQuit() {
        var powerOff = VaultPowerOff()
        powerOff.announce()
        powerOff.answered(quit: false)
        #expect(!powerOff.isPowerOff(reasons: []))
        #expect(powerOff.isPowerOff(reasons: [code("logo")]))
    }

    @Test("a quit that goes ahead leaves the announcement as it was")
    func allowedQuit() {
        var powerOff = VaultPowerOff()
        powerOff.announce()
        powerOff.answered(quit: true)
        #expect(powerOff.isPowerOff(reasons: []))
    }
}
