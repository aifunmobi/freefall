import Foundation
import Testing
@testable import FreefallClient
import FreefallCore

/// No screen capture or system permission prompt. Only exercise the failure callback.
@MainActor
@Suite struct CaptureStartTests {
    @Test func reportsOneActionableErrorPerFailureAndAllowsRetry() {
        var config = SessionConfig()
        config.captureMode = .app
        config.targetApp = "PrivateTestTarget"
        let session = ClientSession(config: config)
        let source = ScreenCapturer(options: session.configCapture(), clock: session.clock) { _ in }
        session.capturer = source
        session.capturing = true
        var errors: [ErrorEvent] = []
        var logs: [String] = []
        session.events.error = { errors.append($0) }
        session.events.log = { logs.append($0) }
        let refused = NSError(domain: "Freefall", code: 2, userInfo: [NSLocalizedDescriptionKey: "PrivateTestTarget"])
        session.captureStartFailed(source, error: refused, permitted: false)
        session.captureStartFailed(source, error: refused, permitted: false)
        #expect(!session.capturing)
        #expect(errors == [ErrorEvent(code: "capture_start", message: "Check Screen Recording permission")])
        session.captureStartFailed(source, error: refused, permitted: true)
        #expect(errors.last?.message == "Show the shared app's window")
        #expect(!logs.joined().contains("PrivateTestTarget"))
        #expect(session.configCapture().mode == .app)
        #expect(session.configCapture().targetApp == config.targetApp)
    }

    @Test func distinguishesMissingSelectionFromOtherCaptureFailures() {
        var config = SessionConfig()
        config.captureMode = .app
        let session = ClientSession(config: config)
        let source = ScreenCapturer(options: session.configCapture(), clock: session.clock) { _ in }
        session.capturer = source
        var errors: [String] = []
        session.events.error = { errors.append($0.message) }
        session.captureStartFailed(source, error: NSError(domain: "Freefall", code: 2), permitted: true)
        session.captureStartFailed(source, error: NSError(domain: "Different", code: 2), permitted: true)
        #expect(errors == ["Choose an app to share", "Screen capture failed. Try reconnecting."])
        #expect(session.configCapture().mode == .app && session.configCapture().targetApp == nil)
    }

    @Test func staleFramesAndErrorsNeverAffectAReplacement() async {
        let session = ClientSession(config: SessionConfig())
        defer { session.close() }
        let old = session.newCapturer()
        session.capturer = old
        session.capturing = true
        var failures: [ErrorEvent] = []
        session.events.error = { failures.append($0) }
        let frame = CapturedFrame(jpeg: Data(), seq: 2, ts: 1, width: 80, height: 60,
                                  display: SecureFieldMaskTests.area, changedRect: [])
        old.onFrame(frame)
        old.onHold?(.noBounds, 0)
        old.stop()
        old.onError?("capture stopped")
        let next = session.newCapturer()
        session.capturer = next
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(session.capturing && failures.isEmpty && session.framesHeld == nil)
        #expect(session.lastScreenFrameAt == nil && !session.stopped)
        next.onFrame(frame)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(session.lastScreenFrameAt != nil)
    }

    @Test func streamLossDropsMappingsStopsInputAndReportsAHoldWithoutAppData() async {
        let session = ClientSession(config: SessionConfig())
        defer { session.close() }
        let source = session.newCapturer()
        session.capturer = source
        session.capturing = true
        session.frames[1] = Mapping(shotW: 160, shotH: 120, display: SecureFieldMaskTests.area)
        session.latest = session.frames[1]
        var sent: [Envelope] = []
        session.connection.sentTap = { sent.append($0) }
        source.stop()
        source.onError?("capture stopped")
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(session.stopped && !session.capturing && session.frames.isEmpty && session.latest == nil)
        #expect(sent.contains { $0.type == EventType.inputNack })
        let state = sent.last { $0.type == EventType.clientState }
        guard case .object(let o) = state?.data else { Issue.record("missing screen hold"); return }
        #expect(o["frames_held"] == .string("screen capture stopped"))
        #expect(o["frontmost_app"] == nil && o["ax_focus"] == nil)
        session.capturer = session.newCapturer()
        session.resumeInput()
        let cmd = WireCommand(cmdID: "x", line: "click 1 1", mode: "dry-run")
        #expect(session.backend(for: cmd) == nil) // The new stream has no frame yet.
    }

    @Test func ignoresLateFailureAfterReplacementOrClose() {
        let session = ClientSession(config: SessionConfig())
        let old = ScreenCapturer(options: CaptureOptions(), clock: session.clock) { _ in }
        let current = ScreenCapturer(options: CaptureOptions(), clock: session.clock) { _ in }
        session.capturer = current
        session.capturing = true
        var errors: [ErrorEvent] = []
        session.events.error = { errors.append($0) }
        let failure = NSError(domain: "Test", code: 1)
        session.captureStartFailed(old, error: failure, permitted: false)
        #expect(session.capturing && errors.isEmpty)
        session.close()
        session.captureStartFailed(current, error: failure, permitted: true)
        #expect(session.capturing && errors.isEmpty)
    }
}
