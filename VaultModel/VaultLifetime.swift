import CoreServices
import Foundation

// The app runs only while the vault gives it a reason: with no window of it shown, it quits unless
// the vault is unlocked, an operation or a password prompt runs, or the user is in the middle of a
// flow. A notice the main window has not shown yet brings the window back instead, as it is the only
// place that shows the notice when notifications are off.
nonisolated enum VaultLifetime {
    struct State: Equatable, Sendable {
        // Nothing is decided before the first status is known and the main window was shown once.
        var started = false
        var unlocked = false
        var busy = false
        var asking = false
        var interacting = false
        var unseenNotice = false
    }

    enum Verdict: Equatable, Sendable {
        case stay
        case showWindow
        case quit
    }

    // A hidden app counts as showing a window only if one was on screen when it was hidden: Hide
    // Others leaves a windowless app hidden, and that one must still quit.
    static func windowShown(visible: Bool, hidden: Bool, hiddenWithWindow: Bool) -> Bool {
        visible || (hidden && hiddenWithWindow)
    }

    static func verdict(_ state: State, windowShown: Bool) -> Verdict {
        guard !windowShown, state.started else { return .stay }
        if state.unseenNotice { return .showWindow }
        if state.unlocked || state.busy || state.asking || state.interacting { return .stay }
        return .quit
    }
}

// A logout, restart or shutdown locks anyway without asking. Its quit is known by the Apple event's
// reason or, should that be unreadable, by NSWorkspace's announcement before it. A quit with no
// Apple event at all — the app's own Quit — is always the user's, so an announcement whose logout
// was cancelled before the app was asked never decides one; a refused quit clears it as well.
nonisolated struct VaultPowerOff: Equatable, Sendable {
    private(set) var announced = false

    static let reasons: Set<OSType> = Set(
        [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAEShowShutdownDialog, kAERestart, kAEShutDown].map { OSType($0) }
    )

    mutating func announce() {
        announced = true
    }

    mutating func answered(quit: Bool) {
        if !quit { announced = false }
    }

    // nil: the quit came with no Apple event.
    func isPowerOff(reasons codes: [OSType]?) -> Bool {
        guard let codes else { return false }
        let readable = codes.filter { $0 != 0 }
        guard !readable.isEmpty else { return announced }
        return readable.contains { Self.reasons.contains($0) }
    }
}
