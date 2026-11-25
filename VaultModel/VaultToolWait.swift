import Foundation

nonisolated enum VaultTool: String, CaseIterable, Equatable, Sendable {
    case diskutil
    case mdutil
    case qlmanage

    var name: String { rawValue }

    var path: String {
        switch self {
        case .diskutil: "/usr/sbin/diskutil"
        case .mdutil: "/usr/bin/mdutil"
        case .qlmanage: "/usr/bin/qlmanage"
        }
    }

    var stoppedMessage: String { String(localized: "\(name) was stopped before it answered.") }

    // For the debug log: the verbs and options of a run, never a path, a UUID or a size.
    static func verb(_ arguments: [String]) -> String {
        arguments.filter { verbWords.contains($0) }.joined(separator: " ")
    }

    private static let verbWords: Set<String> = [
        "info", "image", "create", "attach", "--noMount", "unmount", "mount", "readOnly", "nobrowse", "eject", "force", "-s", "-i",
        "off", "-r", "cache",
    ]
}

extension Duration {
    // For the debug log's timings.
    nonisolated var logSeconds: String {
        let (whole, fraction) = components
        return String(format: "%.3f s", Double(whole) + Double(fraction) / 1e18)
    }
}

// The runner reads it from the task that asked for the tool.
nonisolated enum VaultToolStep: Equatable, Sendable {
    case unlocking
    case locking
    case checking

    @TaskLocal static var current: VaultToolStep?

    static func phrase(_ step: VaultToolStep?) -> String {
        switch step {
        case .unlocking: String(localized: "unlocking the vault")
        case .locking: String(localized: "locking the vault")
        case .checking: String(localized: "checking the vault's disk")
        case nil: String(localized: "working on the vault")
        }
    }
}

// The vault's tool runs and the one notification that says one of them stopped answering. A run has
// one timer at most: the patience from its start, then, after each Stop Waiting, the short wait that
// brings the notification back while the tool has not ended. A run is signalled only until it has
// exited, while its pid is still the app's unreaped child and no number macOS may have reused.
nonisolated struct VaultToolWaits: Equatable, Sendable {
    static let identifier = "tool.waiting"
    static let category = "cue-vault-waiting"
    static let stopAction = "tool.stop-waiting"
    static let patience = Duration.seconds(30)
    static let afterStop = Duration.seconds(5)

    enum Signal: Equatable, Sendable {
        case terminate
        case kill
    }

    enum Change: Equatable, Sendable {
        case none
        case show(LocalNoticeText, sound: Bool)
        case hide
    }

    struct Stop: Equatable, Sendable {
        var run: UInt64
        var pid: Int32
        var signal: Signal
    }

    private struct Run: Equatable, Sendable {
        var pid: Int32
        var tool: VaultTool
        var step: VaultToolStep?
        var exited = false
        var overdue = false
        var noticed = false
        var stops = 0
    }

    private var runs: [UInt64: Run] = [:]

    var count: Int { runs.count }

    mutating func started(_ run: UInt64, pid: Int32, tool: VaultTool, step: VaultToolStep?) {
        runs[run] = Run(pid: pid, tool: tool, step: step)
    }

    // The run's timer fired.
    mutating func overdue(_ id: UInt64) -> Change {
        guard var run = runs[id], !run.exited else { return .none }
        run.overdue = true
        run.noticed = true
        runs[id] = run
        return Self.show(run)
    }

    // From here on the pid may be reaped, so no signal goes to it.
    mutating func exited(_ id: UInt64) {
        runs[id]?.exited = true
    }

    // Whether the run was stopped, and what becomes of the notification: another run still overdue
    // takes it over.
    mutating func finished(_ id: UInt64) -> (change: Change, stopped: Bool) {
        guard let run = runs.removeValue(forKey: id) else { return (.none, false) }
        guard run.noticed else { return (.none, run.stops > 0) }
        if let other = runs.filter({ $0.value.overdue }).max(by: { $0.key < $1.key })?.value {
            return (Self.show(other, sound: false), run.stops > 0)
        }
        return (.hide, run.stops > 0)
    }

    // Stop Waiting: every overdue run that has not exited, asked to end first, killed after that.
    // macOS takes the notification away with the press; the runner arms `afterStop` for each.
    mutating func stop() -> [Stop] {
        var stops: [Stop] = []
        for (id, var run) in runs where run.overdue && !run.exited {
            stops.append(Stop(run: id, pid: run.pid, signal: run.stops == 0 ? .terminate : .kill))
            run.stops += 1
            run.overdue = false
            runs[id] = run
        }
        return stops.sorted { $0.run < $1.run }
    }

    static func text(tool: VaultTool, step: VaultToolStep?, stopped: Bool) -> LocalNoticeText {
        let name = tool.name
        let during = VaultToolStep.phrase(step)
        guard stopped else {
            return LocalNoticeText(
                title: String(localized: "Vault is waiting for macOS"), subtitle: "",
                body: String(localized: "\(name) has not answered for \(patience.components.seconds) seconds while \(during). Your vault stays as it is. Stop Waiting ends \(name); nothing is lost.")
            )
        }
        return LocalNoticeText(
            title: String(localized: "Vault is still waiting for macOS"), subtitle: "",
            body: String(localized: "\(name) did not end when asked while \(during). Your vault stays as it is. Stop Waiting ends \(name) at once; nothing is lost.")
        )
    }

    private static func show(_ run: Run, sound: Bool? = nil) -> Change {
        .show(text(tool: run.tool, step: run.step, stopped: run.stops > 0), sound: sound ?? (run.stops == 0))
    }
}
