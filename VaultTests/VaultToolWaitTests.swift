import Foundation
import Testing

@Suite("Vault tool waits")
struct VaultToolWaitTests {
    private func started(_ runs: [(UInt64, Int32)] = [(1, 501)], tool: VaultTool = .diskutil, step: VaultToolStep? = .locking) -> VaultToolWaits {
        var waits = VaultToolWaits()
        for (run, pid) in runs {
            waits.started(run, pid: pid, tool: tool, step: step)
        }
        return waits
    }

    @Test("a run that ends in time shows and hides nothing")
    func inTime() {
        var waits = started()
        let finished = waits.finished(1)
        #expect(finished.change == .none && !finished.stopped)
        #expect(waits.count == 0)
    }

    @Test("an overdue run shows the notice with a sound, and its end hides it")
    func overdueThenHidden() {
        var waits = started()
        let shown = waits.overdue(1)
        #expect(shown == .show(VaultToolWaits.text(tool: .diskutil, step: .locking, stopped: false), sound: true))
        let finished = waits.finished(1)
        #expect(finished.change == .hide && !finished.stopped)
    }

    @Test("Stop Waiting asks first and kills after that, the pid of the run only")
    func stopEscalates() {
        var waits = started([(1, 501), (2, 502)])
        _ = waits.overdue(1)
        let first = waits.stop()
        #expect(first == [.init(run: 1, pid: 501, signal: .terminate)])
        #expect(waits.stop().isEmpty, "a run is signalled again only once its notice is back")
        let back = waits.overdue(1)
        #expect(back == .show(VaultToolWaits.text(tool: .diskutil, step: .locking, stopped: true), sound: false))
        #expect(waits.stop() == [.init(run: 1, pid: 501, signal: .kill)])
        let finished = waits.finished(1)
        #expect(finished.change == .hide && finished.stopped)
    }

    @Test("no signal goes to a pid once its tool has exited, nor to a run that has ended")
    func noSignalAfterExit() {
        var waits = started()
        _ = waits.overdue(1)
        waits.exited(1)
        #expect(waits.stop().isEmpty)
        #expect(waits.overdue(1) == .none)
        _ = waits.finished(1)
        #expect(waits.stop().isEmpty)
        #expect(waits.overdue(1) == .none)
        #expect(waits.finished(1).change == .none)
    }

    @Test("a run signalled by Stop Waiting reports itself stopped at its end")
    func stoppedFlagFollowsStops() {
        var waits = started()
        _ = waits.overdue(1)
        _ = waits.stop()
        waits.exited(1)
        #expect(waits.finished(1).stopped)
    }

    @Test("when the run behind the notice ends, another overdue run takes it over")
    func handOver() {
        var waits = started([(1, 501)], tool: .qlmanage, step: nil)
        waits.started(2, pid: 502, tool: .diskutil, step: .unlocking)
        _ = waits.overdue(1)
        _ = waits.overdue(2)
        let first = waits.finished(2)
        #expect(first.change == .show(VaultToolWaits.text(tool: .qlmanage, step: nil, stopped: false), sound: false))
        #expect(waits.finished(1).change == .hide)
    }

    @Test("the notice names the tool and the step, never more")
    func text() {
        let text = VaultToolWaits.text(tool: .diskutil, step: .locking, stopped: false)
        #expect(text.title == "Vault is waiting for macOS")
        #expect(text.body.hasPrefix("diskutil has not answered for 30 seconds while locking the vault."))
        #expect(text.body.contains("Stop Waiting ends diskutil"))
        #expect(!text.body.contains("/"))
        let again = VaultToolWaits.text(tool: .mdutil, step: .unlocking, stopped: true)
        #expect(again.title != text.title && again.body.contains("mdutil") && again.body.contains("unlocking the vault"))
        #expect(VaultToolWaits.text(tool: .mdutil, step: .checking, stopped: false).body.contains("checking the vault's disk"))
        #expect(VaultToolWaits.text(tool: .qlmanage, step: nil, stopped: false).body.contains("working on the vault"))
    }

    @Test("the wait has an identifier and a category of its own among the vault's")
    func identifiers() {
        #expect(VaultToolWaits.identifier.contains("."))
        #expect(VaultToolWaits.identifier != VaultNotice.stopped(saved: true).identifier)
        #expect(VaultToolWaits.category != VaultNotice.category)
        #expect(VaultToolWaits.afterStop < VaultToolWaits.patience)
    }

    @Test("every tool runs by its absolute path and is named by its own name")
    func tools() {
        for tool in VaultTool.allCases {
            #expect(tool.path.hasPrefix("/") && tool.path.hasSuffix("/\(tool.name)"))
            #expect(tool.stoppedMessage.hasPrefix(tool.name))
        }
    }

    @Test("a stopped tool's notice says whether the vault was saved")
    func stoppedNotice() {
        let saved = VaultNotice.stopped(saved: true).text
        let unsaved = VaultNotice.stopped(saved: false).text
        #expect(saved.title == "Vault still unlocked" && saved.body.contains("saved"))
        #expect(unsaved.body.contains("Nothing was written"))
    }

    @Test("the debug log names a run by its verbs and options, never a path, a UUID or a size")
    func verbs() {
        let uuid = "6EBD212C-DD9E-483F-8F70-2DD3B40C26E7"
        #expect(VaultTool.verb(["info", "-plist", uuid]) == "info")
        #expect(VaultTool.verb(["mount", "readOnly", "nobrowse", "-mountPoint", "/Users/u/Library/Application Support/Cue Vault/Session/Mount", uuid]) == "mount readOnly nobrowse")
        #expect(VaultTool.verb(["image", "--stdinpassphrase", "create", "--encrypt", "blank", "--format", "ASIF", "--size", "9Gi", "--volumeName", "Vault", "-fs", "APFS", "/x/session.asif"]) == "image create")
        #expect(VaultTool.verb(["eject", "force", uuid]) == "eject force")
        #expect(VaultTool.verb(["unmount", uuid]) == "unmount")
        #expect(VaultTool.verb(["-r", "cache"]) == "-r cache")
        #expect(Duration.milliseconds(1_234).logSeconds == "1.234 s")
    }
}
