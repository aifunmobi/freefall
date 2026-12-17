import Foundation
import Testing
@testable import FreefallClient
import FreefallCore

/// The socket used for late delegate callbacks stays suspended, with no network.
@Suite struct BrainConnectionTests {
    @Test @MainActor func closeIsFinalEvenWithALateOpen() async {
        let connection = BrainConnection(url: SessionConfig().brainURL)
        let transport = URLSession(configuration: .ephemeral)
        defer { transport.invalidateAndCancel() }
        let socket = transport.webSocketTask(with: connection.url)
        var callbacks = 0
        connection.onOpen = { callbacks += 1 }
        connection.onClose = { _ in callbacks += 1 }
        connection.close()
        connection.close()
        connection.urlSession(transport, webSocketTask: socket, didOpenWithProtocol: nil)
        connection.urlSession(transport, webSocketTask: socket, didCloseWith: .goingAway, reason: nil)
        connection.send(Envelope(type: "late", ts: 0))
        connection.send(media: MediaFrame(kind: .pcm16, ts: 0, seq: 1, payload: Data()))
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(!connection.isOpen && callbacks == 0)
        #expect(connection.sentEvents == 0 && connection.sentFrames == 0)
    }

    @Test func simultaneousAudioAndFrameSubmissionPreservesCounts() {
        let connection = BrainConnection(url: SessionConfig().brainURL)
        DispatchQueue.concurrentPerform(iterations: 400) { i in
            connection.send(media: MediaFrame(kind: i.isMultiple(of: 2) ? .pcm16 : .jpeg, ts: 1,
                                              seq: UInt32(i), payload: Data()))
        }
        #expect(connection.sentFrames == 400)
        connection.close()
    }
}
