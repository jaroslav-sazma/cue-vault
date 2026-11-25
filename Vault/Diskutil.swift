import Darwin
import Foundation
import Security
import Synchronization
import os

nonisolated struct ToolResult: Sendable {
    var status: Int32
    var output: Data
    var errors: String
    // Ended by Stop Waiting before it answered.
    var stopped = false

    var text: String { String(decoding: output, as: UTF8.self) }
    var summary: String { (errors.isEmpty ? text : errors).trimmingCharacters(in: .whitespacesAndNewlines) }
}

nonisolated enum Tool {
    static func mdutil(_ arguments: [String]) async -> ToolResult {
        await runTool(.mdutil, arguments)
    }

    static func qlmanage(_ arguments: [String]) async -> ToolResult {
        await runTool(.qlmanage, arguments)
    }
}

// The only way to diskutil, and to the one disk change made without it. A command that changes a disk
// exists only as a VerifiedDiskCommand or a VerifiedUnmount, which VaultSessionGuard makes from facts
// read right before it runs; the runner is private to this file. Only `info` reaches diskutil without
// that check, and only for a volume UUID or a device name.
nonisolated enum Diskutil {
    // unmount(2) of the verified path, following no link there; 0 or the errno. A system call, not a
    // tool, so no Stop Waiting reaches it; off the cooperative pool, as it writes out what the volume
    // still holds in memory first.
    static func unmount(_ verified: VerifiedUnmount) async -> Int32 {
        await offPool {
            let started = ContinuousClock.now
            let code = Darwin.unmount(verified.path, MNT_NOFOLLOW) == 0 ? 0 : errno
            log.debug("unmount(2): \((ContinuousClock.now - started).logSeconds, privacy: .public), \(code == 0 ? "done" : String(cString: strerror(code)), privacy: .public)")
            return code
        }
    }

    static func info(_ target: String) async -> ToolResult {
        guard VaultSessionGuard.isQueryTarget(target) else {
            return ToolResult(status: -1, output: Data(), errors: String(localized: "not a volume or a disk"))
        }
        return await runTool(.diskutil, ["info", "-plist", target])
    }

    static func run(_ command: VerifiedDiskCommand, passphrase: SessionKey? = nil) async -> ToolResult {
        guard command.takesPassphrase == (passphrase != nil) else {
            return ToolResult(status: -1, output: Data(), errors: String(localized: "the passphrase does not go with the command"))
        }
        return await offPool { runBlocking(.diskutil, command.arguments, input: passphrase) }
    }

    // Stop Waiting on the notification of a tool that does not answer.
    static func stopWaiting() {
        ToolWatch.shared.stop()
    }

    static func reportWaits(to sink: @escaping @Sendable (VaultToolWaits.Change) -> Void) {
        ToolWatch.shared.report(to: sink)
    }
}

// The session image's passphrase: 32 random bytes as hex, held only in memory and wiped when the
// session ends. diskutil reads one line of it from its standard input.
nonisolated final class SessionKey: @unchecked Sendable {
    private var line: [UInt8]

    // Written in place into one buffer allocated at its final size, so no copy of the key is left
    // behind unwiped; the random bytes are wiped once they are spelled out.
    init() {
        var bytes = [UInt8](repeating: 0, count: 32)
        var spelled = [UInt8](repeating: 0, count: 2 * 32 + 1)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed with \(status)")
        bytes.withUnsafeBufferPointer { random in
            spelled.withUnsafeMutableBufferPointer { out in
                func digit(_ value: UInt8) -> UInt8 { value < 10 ? 0x30 + value : 0x57 + value }
                for index in 0 ..< random.count {
                    out[2 * index] = digit(random[index] >> 4)
                    out[2 * index + 1] = digit(random[index] & 0x0f)
                }
                out[out.count - 1] = UInt8(ascii: "\n")
            }
        }
        bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        line = spelled
    }

    deinit {
        line.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    }

    fileprivate func write(to descriptor: Int32) -> Bool {
        line.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }
}

// The tools run on a GCD thread, never on the cooperative pool, which an attach or an eject would hold
// for seconds. The step goes along, for the notice of a hung tool.
private nonisolated func offPool<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
    let step = VaultToolStep.current
    return await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.resume(returning: VaultToolStep.$current.withValue(step) { body() })
        }
    }
}

private nonisolated func runTool(_ tool: VaultTool, _ arguments: [String]) async -> ToolResult {
    await offPool { runBlocking(tool, arguments) }
}

private nonisolated let log = Logger(subsystem: "app.cue.vault", category: "vault")

// No shell: absolute tool paths, arguments as an array, and an environment of its own, so nothing of
// the user's reaches a tool; with LC_ALL=C their messages are English whatever the app's language,
// and pass through untranslated. The tool gets only its standard streams, its input /dev/null or the
// passphrase. No tool is timed out: one that has not answered after 30 s is only reported
// (ToolWatch), and only the user's Stop Waiting ends it.
private nonisolated let toolEnvironment = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=C"]

private nonisolated func runBlocking(_ tool: VaultTool, _ arguments: [String], input: SessionKey? = nil) -> ToolResult {
    let path = tool.path
    func failed(_ code: Int32) -> ToolResult {
        ToolResult(status: -1, output: Data(), errors: String(cString: strerror(code)))
    }
    var output: [Int32] = [-1, -1]
    var errors: [Int32] = [-1, -1]
    var feed: [Int32] = [-1, -1]
    guard pipe(&output) == 0 else { return failed(errno) }
    guard pipe(&errors) == 0 else {
        let code = errno
        output.forEach { close($0) }
        return failed(code)
    }
    if input != nil, pipe(&feed) != 0 {
        let code = errno
        (output + errors).forEach { close($0) }
        return failed(code)
    }
    var parentEnds = [output[0], errors[0]] + (input != nil ? [feed[1]] : [])
    var childEnds = [output[1], errors[1]] + (input != nil ? [feed[0]] : [])
    func closeAll() { (parentEnds + childEnds).forEach { close($0) } }
    for end in parentEnds + childEnds { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
    // A tool that exits before it reads the passphrase must not take the app down with SIGPIPE.
    if input != nil { _ = fcntl(feed[1], F_SETNOSIGPIPE, 1) }
    var actions: posix_spawn_file_actions_t?
    let initialized = posix_spawn_file_actions_init(&actions)
    guard initialized == 0 else {
        closeAll()
        return failed(initialized)
    }
    defer { posix_spawn_file_actions_destroy(&actions) }
    var planned = input != nil
        ? posix_spawn_file_actions_adddup2(&actions, feed[0], 0)
        : posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    if planned == 0 { planned = posix_spawn_file_actions_adddup2(&actions, output[1], 1) }
    if planned == 0 { planned = posix_spawn_file_actions_adddup2(&actions, errors[1], 2) }
    guard planned == 0 else {
        closeAll()
        return failed(planned)
    }
    var attributes: posix_spawnattr_t?
    let ready = posix_spawnattr_init(&attributes)
    guard ready == 0 else {
        closeAll()
        return failed(ready)
    }
    defer { posix_spawnattr_destroy(&attributes) }
    var defaults = sigset_t()
    var mask = sigset_t()
    sigfillset(&defaults)
    sigemptyset(&mask)
    planned = posix_spawnattr_setsigdefault(&attributes, &defaults)
    if planned == 0 { planned = posix_spawnattr_setsigmask(&attributes, &mask) }
    if planned == 0 {
        planned = posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    }
    guard planned == 0 else {
        closeAll()
        return failed(planned)
    }
    let argv = ([path] + arguments).map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    let envp = toolEnvironment.map { strdup($0) } + [nil]
    defer { envp.forEach { free($0) } }
    var pid: pid_t = 0
    let started = ContinuousClock.now
    let spawned = posix_spawn(&pid, path, &actions, &attributes, argv, envp)
    childEnds.forEach { close($0) }
    childEnds = []
    guard spawned == 0 else {
        parentEnds.forEach { close($0) }
        return failed(spawned)
    }
    parentEnds = []
    if let input {
        if !input.write(to: feed[1]) { log.error("\(tool.name, privacy: .public): the passphrase could not be handed over") }
        close(feed[1])
    }
    let watched = ToolWatch.shared.begin(pid: pid, tool: tool, step: VaultToolStep.current)
    // Both pipes drain at once, so neither tool output can fill its pipe and stall the tool.
    let errorData = Mutex(Data())
    let drained = DispatchGroup()
    let errorEnd = errors[0]
    DispatchQueue.global(qos: .userInitiated).async(group: drained) {
        let data = FileHandle(fileDescriptor: errorEnd, closeOnDealloc: true).readDataToEndOfFile()
        errorData.withLock { $0 = data }
    }
    let outputData = FileHandle(fileDescriptor: output[0], closeOnDealloc: true).readDataToEndOfFile()
    drained.wait()
    ToolWatch.shared.awaitExit(pid, run: watched)
    var status: Int32 = 0
    var reaped: pid_t
    repeat {
        reaped = waitpid(pid, &status, 0)
    } while reaped == -1 && errno == EINTR
    let reapError = reaped == -1 ? errno : 0
    let stopped = ToolWatch.shared.end(watched)
    guard reapError == 0 else { return failed(reapError) }
    let code = status & 0x7f == 0 ? (status >> 8) & 0xff : -(status & 0x7f)
    log.debug("tool \(tool.name, privacy: .public) \(VaultTool.verb(arguments), privacy: .public): \((ContinuousClock.now - started).logSeconds, privacy: .public), status \(code)")
    if stopped {
        return ToolResult(status: code, output: outputData, errors: tool.stoppedMessage, stopped: true)
    }
    return ToolResult(status: code, output: outputData, errors: String(decoding: errorData.withLock { $0 }, as: UTF8.self))
}

// The one timer of a tool run: armed when the tool is spawned, for 30 s, and after each Stop Waiting
// for the short wait that brings the notice back; cancelled the moment the tool is reaped. The notice
// changes are handed on under the lock, so a hide never overtakes the show before it.
private nonisolated final class ToolWatch: Sendable {
    static let shared = ToolWatch()

    private struct State {
        var waits = VaultToolWaits()
        var timers: [UInt64: (token: UInt64, task: Task<Void, Never>)] = [:]
        var next: UInt64 = 0
        var sink: (@Sendable (VaultToolWaits.Change) -> Void)?
    }

    private let state = Mutex(State())

    func report(to sink: @escaping @Sendable (VaultToolWaits.Change) -> Void) {
        state.withLock { $0.sink = sink }
    }

    func begin(pid: pid_t, tool: VaultTool, step: VaultToolStep?) -> UInt64 {
        state.withLock { state in
            let run = state.next
            state.next += 1
            state.waits.started(run, pid: pid, tool: tool, step: step)
            arm(run, after: VaultToolWaits.patience, in: &state)
            return run
        }
    }

    // The pid stays the child's until waitpid reaps it: waitid with WNOWAIT waits for the exit without
    // reaping, so no signal of a stop can reach a process that took the number afterwards. Should it
    // fail, the run counts as exited and is not signalled any more.
    func awaitExit(_ pid: pid_t, run: UInt64) {
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
        state.withLock { $0.waits.exited(run) }
    }

    // Whether the run was stopped.
    func end(_ run: UInt64) -> Bool {
        state.withLock { state in
            state.timers.removeValue(forKey: run)?.task.cancel()
            let (change, stopped) = state.waits.finished(run)
            deliver(change, in: state)
            return stopped
        }
    }

    func stop() {
        state.withLock { state in
            for stop in state.waits.stop() {
                kill(stop.pid, stop.signal == .terminate ? SIGTERM : SIGKILL)
                arm(stop.run, after: VaultToolWaits.afterStop, in: &state)
            }
        }
    }

    private func fire(_ run: UInt64, token: UInt64) {
        state.withLock { state in
            guard state.timers[run]?.token == token else { return }
            state.timers[run] = nil
            deliver(state.waits.overdue(run), in: state)
        }
    }

    // Sleep does not count: a tool the Mac's sleep held up is not taken for a hung one at wake.
    private func arm(_ run: UInt64, after delay: Duration, in state: inout State) {
        state.timers[run]?.task.cancel()
        let token = state.next
        state.next += 1
        state.timers[run] = (token, Task {
            try? await Task.sleep(for: delay, tolerance: .seconds(1), clock: .suspending)
            guard !Task.isCancelled else { return }
            self.fire(run, token: token)
        })
    }

    private func deliver(_ change: VaultToolWaits.Change, in state: State) {
        if change != .none { state.sink?(change) }
    }
}
