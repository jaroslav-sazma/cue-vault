import AppKit
import os

// Release and Debug share ~/Library/Application Support/Cue Vault/ — the session's image and its
// mount point — and both claim the .cuevault type, so a second copy of either would attach, lock or
// take over the same session as the first. The copy already running wins; the new one exits before
// it touches any of the shared state.
enum SingleInstance {
    static let bundleIdentifiers = ["app.cue.vault", "app.cue.vault.debug"]

    static func exitIfAnotherRuns() {
        let me = ProcessInfo.processInfo.processIdentifier
        let other = bundleIdentifiers
            .flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .first { $0.processIdentifier != me && !$0.isTerminated }
        guard let other else { return }
        Logger(subsystem: "app.cue.vault", category: "app").info(
            "another instance runs (\(other.bundleIdentifier ?? "?", privacy: .public) pid \(other.processIdentifier, privacy: .public)), exiting"
        )
        exit(0)
    }
}
