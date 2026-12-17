import Foundation
@testable import FreefallCore
import Testing
@testable import FreefallClient

@MainActor
struct SessionAccessClientTests {
    @Test func denyingEitherRequiredPermissionBlocksEvenASessionCreatedEvent() {
        for capability in [SessionAccess.Capability.screen, .accessibility] {
            var config = SessionConfig()
            config.access.set(capability, to: .off)
            let client = ClientSession(config: config)
            var disconnected = false
            client.events.disconnected = { _ in disconnected = true }
            client.start()
            #expect(disconnected && client.tap == nil)
            #expect(!client.created(SessionCreated(session: "denied")))
            #expect(client.capturer == nil && client.stateTimer == nil)
            client.sendText("test")
            client.beginTalk()
            client.sendAudio(Data([0, 0]), seq: 1)
            client.endAudio()
            client.publishState()
            #expect(client.connection.sentFrames == 0 && client.connection.sentEvents == 0)
            #expect(client.backend(for: WireCommand(cmdID: "x", line: "click 1 1", mode: "background")) == nil)
        }
    }

    @Test func controlAndMonitoringCapsSurviveAnInconsistentModeRequest() {
        for capability in [SessionAccess.Capability.control, .inputMonitoring] {
            for mode in [InputMode.background, .drive] {
                var config = SessionConfig()
                config.access.set(capability, to: .off)
                config.mode = mode
                config.driveConsent = true
                let client = ClientSession(config: config)
                #expect(client.config.mode == .guide)
                #expect(client.executor.inputBackend == "none")
                #expect(!client.config.driveConsent)
                if capability == .inputMonitoring { #expect(!client.config.inputTap) }
                #expect(client.backend(for: WireCommand(cmdID: "x", line: "click 1 1", mode: mode.rawValue)) == nil)
                #expect(client.backend(for: WireCommand(cmdID: "y", line: "point 1 1", mode: "guide")) != nil)
                #expect(!client.insertAnswer("Hello"))
                #expect(client.connection.sentEvents == 0)
            }
        }
    }

    @Test func noAudioOrMemoryWhenRestrictedAndNoLateSendsAfterClose() {
        var config = SessionConfig()
        config.access.set(.microphone, to: .off)
        config.access.set(.memory, to: .off)
        let client = ClientSession(config: config)
        client.beginTalk()
        client.sendAudio(Data([0, 0]), seq: 1)
        client.endAudio()
        client.startLive()
        client.setMemory("Private task")
        #expect(!client.config.sendsMicrophone)
        #expect(client.connection.sentFrames == 0 && client.connection.sentEvents == 0)
        #expect(client.talk.copy.isEmpty)
        client.sendText("plain text")
        #expect(client.connection.sentEvents == 1)
        client.close()
        client.sendText("late")
        client.resumeInput()
        #expect(client.stopped && client.connection.sentEvents == 1)
        #expect(!client.created(SessionCreated(session: "stale")))
    }

    @Test func anExpiredGrantStallsTheOldClientWithoutWaitingForTheMainThread() {
        var config = SessionConfig()
        config.access.set(.microphone, to: .day, at: Date(timeIntervalSince1970: 10))
        let client = ClientSession(config: config)
        client.sendText("after midnight")
        client.sendAudio(Data([0, 0]), seq: 1)
        client.endAudio()
        #expect(!client.accessValid && !client.mayTalk)
        #expect(client.connection.sentEvents == 0 && client.connection.sentFrames == 0)
        #expect(client.backend(for: WireCommand(cmdID: "expired", line: "click 1 1", mode: "background")) == nil)
    }

    @Test func appWaitsForTheExternalBrainsRecipientListBeforeSendingAnything() {
        var config = SessionConfig()
        config.waitForRecipients = true
        config.captureEnabled = false
        let client = ClientSession(config: config)
        defer { client.close() }
        client.sendAudio(Data([0, 0]), seq: 1)
        client.sendText("before disclosure")
        client.setMemory("context")
        client.publishState()
        #expect(client.connection.sentEvents == 0 && client.connection.sentFrames == 0)
        client.handle(Envelope(type: EventType.sessionCreated, ts: 0,
                               data: ["session": "ext", "brain": "freefall/0.3", "provider": "fake:demo"]))
        client.sendText("after disclosure")
        #expect(client.connection.sentEvents == 1)
    }

    @Test func closingFromTheDisclosureCheckStartsNoCaptureOrStateTimer() {
        var config = SessionConfig()
        config.captureEnabled = false
        config.blankFrames = true
        config.mode = .dryRun
        let client = ClientSession(config: config)
        client.events.connected = { [weak client] _ in client?.close() }
        client.handle(Envelope(type: EventType.sessionCreated, ts: 0,
                               data: ["session": "s", "brain": "freefall/0.3", "provider": "fake:demo"]))
        #expect(client.stopped)
        #expect(client.capturer == nil && client.blankTimer == nil && client.stateTimer == nil)
    }
}
