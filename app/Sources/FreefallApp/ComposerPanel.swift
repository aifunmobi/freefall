import AppKit
import FreefallClient
import FreefallCore
import SwiftUI

/// A non-modal panel that stays visible when a request returns focus to
/// another app. The user can type into it when it is explicitly activated.
final class ComposerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    private var dragOffset: CGPoint?
    private weak var state: AppState?

    init(state: AppState, showDetails: @escaping () -> Void) {
        self.state = state
        super.init(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        let view = ComposerView(state: state, showDetails: showDetails,
                                hide: { [weak self] in self?.hideBar() },
                                reposition: { [weak self] slot in self?.position(at: slot) },
                                move: { [weak self] ended in self?.dragBar(ended: ended) },
                                resize: { [weak self] size in self?.resizeBar(size) })
        let host = NSHostingView(rootView: view)
        contentView = host
        setContentSize(host.fittingSize)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        setAccessibilityLabel("Freefall command bar")
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    override func sendEvent(_ event: NSEvent) {
        guard !InjectedInput.isOurs(event.cgEvent) else { return }
        super.sendEvent(event)
    }

    private var pointerScreen: NSScreen? {
        let all = NSScreen.screens
        let visible = CommandBox.visibleFrame(at: NSEvent.mouseLocation, screens: all.map { ($0.frame, $0.visibleFrame) })
        return all.first { $0.visibleFrame == visible } ?? NSScreen.main
    }

    func showBar() {
        dragOffset = nil
        if let state { position(at: state.composerPosition, on: pointerScreen) }
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }

    func hideBar() {
        let wasKey = isKeyWindow
        orderOut(nil)
        if wasKey { NSApp.deactivate() }
    }

    @objc private func screenChanged() {
        if isVisible, let state { position(at: state.composerPosition) }
    }

    private func position(at slot: CommandBox.Position, on display: NSScreen? = nil) {
        guard let area = (display ?? screen ?? pointerScreen)?.visibleFrame else { return }
        state?.composerPosition = slot
        setFrameOrigin(slot.origin(size: frame.size, in: area))
    }

    /// Longer drafts grow down. Keep the same top edge and snap position.
    func resizeBar(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size != frame.size else { return }
        let wanted = CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
        let next = screen.map { CommandBox.clamped(wanted, to: $0.visibleFrame) } ?? wanted
        setFrame(next, display: true)
    }

    private func dragBar(ended: Bool) {
        guard let display = pointerScreen else { return }
        if ended {
            dragOffset = nil
            position(at: .nearest(to: frame, in: display.visibleFrame), on: display)
            return
        }
        let point = NSEvent.mouseLocation
        let offset = dragOffset ?? CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        dragOffset = offset
        setFrameOrigin(CGPoint(x: point.x - offset.x, y: point.y - offset.y))
    }
}
