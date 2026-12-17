import Foundation
import FreefallCore
import Testing
@testable import FreefallClient

@MainActor
struct ActionSpeedTests {
    @Test func delaysAreMinimumsAndNeverApplyDuringHoldsOrToReleases() {
        let key = Command.press(keys: ["a"])
        #expect(ActionSpeed.deliberate.delay(before: key, lastAction: 2, now: 2, holding: false) == 0.4)
        #expect(ActionSpeed.balanced.delay(before: key, lastAction: 2, now: 2, holding: false) == 0.1)
        #expect(ActionSpeed.fast.delay(before: key, lastAction: 2, now: 2, holding: false) == 0)
        #expect(ActionSpeed.deliberate.delay(before: key, lastAction: nil, now: 2, holding: false) == 0)
        #expect(ActionSpeed.deliberate.delay(before: key, lastAction: 1, now: 2, holding: false) == 0)
        #expect(ActionSpeed.deliberate.delay(before: key, lastAction: 2, now: 2, holding: true) == 0)
        for command in [Command.release(key: "all"), .holdMouse(button: .left), .releaseMouse, .clearInk, .wait(ms: 20)] {
            #expect(ActionSpeed.deliberate.delay(before: command, lastAction: 2, now: 2, holding: false) == 0)
        }
    }

    @Test func stopCancelsADelayedCommandAndANewRequestCanRunImmediately() async throws {
        var config = SessionConfig()
        config.mode = .dryRun
        config.actionSpeed = .deliberate
        let session = ClientSession(config: config)
        defer { session.close() }
        var completed: [String] = []
        session.events.commandDone = { cmd, _ in completed.append(cmd.cmd_id) }
        session.lastActionAt = session.clock.now()
        session.queue = [WireCommand(cmdID: "cancel", line: "press a", mode: "dry-run")]
        session.pump()
        #expect(session.busy && session.queue.count == 1 && session.inFlight == nil)
        session.userStop()
        #expect(session.queue.isEmpty && !session.inputUnfinished && !session.busy)
        session.resumeInput()
        session.queue = [WireCommand(cmdID: "fresh", line: "press b", mode: "dry-run")]
        session.pump()
        #expect(session.inFlight?.cmd_id == "fresh")
        try await Task.sleep(for: .milliseconds(480))
        #expect(completed == ["fresh"])
    }

    @Test func delayedCommandsRunOnceAndInOrder() async throws {
        var config = SessionConfig()
        config.mode = .dryRun
        config.actionSpeed = .balanced
        let session = ClientSession(config: config)
        defer { session.close() }
        #expect(session.simulation.clock === session.clock)
        #expect(session.executor.clock === session.clock)
        // The executor timestamps the action before handing it back to the
        // main queue. UI callback latency must not count towards this interval.
        var completed: [(String, Double?)] = []
        session.events.commandDone = { cmd, result in
            #expect(result.ok)
            completed.append((cmd.cmd_id, result.postedAt))
        }
        session.queue = ["a", "b"].map { WireCommand(cmdID: $0, line: "press \($0)", mode: "dry-run") }
        session.pump()
        for _ in 0..<200 where completed.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(completed.map(\.0) == ["a", "b"])
        let posted = completed.compactMap { $0.1 }
        try #require(posted.count == 2)
        #expect(posted[1] - posted[0] >= ActionSpeed.balanced.interval)
    }

    @Test func confirmationTimeBelongsOnlyToItsApprovedCommand() {
        let control = OverlayController()
        let session = ClientSession(config: SessionConfig(), overlay: control)
        defer { session.close() }
        var waits: [(String, Double)] = []
        session.events.confirmationWait = { waits.append(($0, $1)) }
        session.confirm(ConfirmRequest(confirmID: "ask", cmdID: "ok", summary: "Publish draft", countdown: 3))
        session.replyToConfirmation("different", approved: true)
        #expect(waits.isEmpty)
        session.replyToConfirmation("ask", approved: true)
        session.replyToConfirmation("ask", approved: true)
        #expect(waits.count == 1 && waits.first?.0 == "ok" && (waits.first?.1 ?? -1) >= 0)
        session.confirm(ConfirmRequest(confirmID: "next", cmdID: "no", summary: "Cancel", countdown: 3))
        session.replyToConfirmation("next", approved: false)
        #expect(waits.count == 1)
    }
}
