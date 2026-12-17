import Foundation
import FreefallCore

/// One WebSocket to the brain (`/v1/session`). Text frames are JSON
/// envelopes, binary frames are media. Callbacks arrive on the main queue.
public final class BrainConnection: NSObject, URLSessionWebSocketDelegate {
    public let url: URL
    public var onEvent: ((Envelope) -> Void)?
    public var onMedia: ((MediaFrame) -> Void)?
    public var onOpen: (() -> Void)?
    public var onClose: ((String) -> Void)?

    // The mic and screen can both send as the socket closes. Synchronize
    // these with the URLSession callbacks, but never run a callback under lock.
    private let lock = NSLock()
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private var ended = false
    private var opened = false
    private var frames = 0
    private var events = 0
    public var isOpen: Bool { lock.withLock { opened } }
    public var sentFrames: Int { lock.withLock { frames } }
    public var sentEvents: Int { lock.withLock { events } }

    public init(url: URL) { self.url = url }

    public func connect() {
        let socket: URLSessionWebSocketTask? = lock.withLock {
            guard !ended, task == nil else { return nil }
            let transport = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
            let socket = transport.webSocketTask(with: url)
            socket.maximumMessageSize = 16 << 20
            session = transport
            task = socket
            return socket
        }
        guard let socket else { return }
        socket.resume()
        receive(socket)
    }

    public func close() { finish(nil) }

    private func finish(_ why: String?) {
        let socket: (URLSession, URLSessionWebSocketTask)? = lock.withLock {
            guard !ended else { return nil }
            ended = true
            opened = false
            defer { session = nil; task = nil }
            guard let session, let task else { return nil }
            return (session, task)
        }
        // Invalidating cancels the socket and breaks URLSession's strong
        // reference to its delegate. A second error cannot notify twice.
        guard let (transport, socketTask) = socket else { return }
        if why == nil { socketTask.cancel(with: .normalClosure, reason: nil) }
        transport.invalidateAndCancel()
        if let why { DispatchQueue.main.async { self.onClose?(why) } }
    }

    /// Tests read outgoing events here (no socket needed).
    var sentTap: ((Envelope) -> Void)?

    public func send(_ env: Envelope) {
        guard let text = try? env.encoded() else { return }
        let accepted = lock.withLock {
            guard !ended else { return false }
            events += 1
            return true
        }
        guard accepted else { return }
        sentTap?(env)
        send(.string(text))
    }

    public func send(media: MediaFrame) {
        let accepted = lock.withLock {
            guard !ended else { return false }
            frames += 1
            return true
        }
        if accepted { send(.data(media.encoded())) }
    }

    private func send(_ message: URLSessionWebSocketTask.Message) {
        let socket = lock.withLock { task }
        socket?.send(message) { [weak self] err in
            if let err { self?.finish("send failed: \(err.localizedDescription)") }
        }
    }

    private func receive(_ socket: URLSessionWebSocketTask) {
        socket.receive { [weak self] result in
            guard let self, self.lock.withLock({ self.task === socket }) else { return }
            switch result {
            case .failure(let e):
                self.finish(e.localizedDescription)
            case .success(let msg):
                if case .string(let s) = msg, let env = try? Envelope.decode(s) {
                    DispatchQueue.main.async { if self.isOpen { self.onEvent?(env) } }
                } else if case .data(let d) = msg, let m = try? MediaFrame.decode(d) {
                    DispatchQueue.main.async { if self.isOpen { self.onMedia?(m) } }
                }
                self.receive(socket)
            }
        }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        let accepted = lock.withLock {
            guard task === webSocketTask, !opened else { return false }
            opened = true
            return true
        }
        if accepted { DispatchQueue.main.async { if self.isOpen { self.onOpen?() } } }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                           didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
    {
        guard lock.withLock({ task === webSocketTask }) else { return }
        let r = reason.map { String(decoding: $0, as: UTF8.self) } ?? ""
        finish("closed (\(closeCode.rawValue))\(r.isEmpty ? "" : ": " + r)")
    }
}
