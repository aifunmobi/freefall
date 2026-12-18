import AppKit
import FreefallClient
import FreefallCore
import SwiftUI

/// The shortcut opens this compact, movable companion. It shares the draft,
/// session, permission gates and stop path with the full menu-bar controls.
struct ComposerView: View {
    @ObservedObject var state: AppState
    var showDetails: () -> Void = {}
    var hide: () -> Void = {}
    var reposition: (CommandBox.Position) -> Void = { _ in }
    var move: (_ ended: Bool) -> Void = { _ in }
    var resize: (CGSize) -> Void = { _ in }
    @FocusState private var focused: Bool
    @ViewState private var hovering = false

    private var subtitle: String {
        if state.desktopOpen { return state.desktopActivity ?? "Local only · Close Workspaces and Workflows to resume" }
        if let problem = state.accessProblem() { return problem.short + " · Review permissions" }
        if state.status == .connecting { return "Connecting…" }
        if state.listening { return "Listening · Press ⌘D to send" }
        if state.liveMuted { return "Mic muted · " + state.menuBarTitle }
        if state.live { return "Live · " + state.menuBarTitle }
        if state.label == .waiting { return "Waiting for your confirmation" }
        if state.startingText != nil { return "Waiting for the task to start…" }
        if state.current != nil && canSend { return "Finish or stop the current task to send this draft" }
        if let task = state.current { return task.displayTitle }
        if case .unreachable = state.status { return "Connection lost · Open details" }
        if let answer = state.answer { return answer }
        if state.status == .connected {
            return state.effectiveMode.title + " · " + state.menuBarTitle
        }
        return "Ready to start a new session"
    }

    private var canSend: Bool {
        !state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !state.listening
    }

    private func submit() {
        guard canSend else { return }
        state.ask(state.draft)
        if state.draft.isEmpty {
            // Restore typing focus to the user's app. The bar remains visible.
            focused = false
            NSApp.deactivate()
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                DropMark(size: 20)
                    .frame(width: 27, height: 32)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 2)
                        .onChanged { _ in move(false) }
                        .onEnded { _ in move(true) })
                    .help("Drag to the top left, center or right")
                TextField("Ask Freefall", text: $state.draft, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .accessibilityLabel("Ask Freefall")
                    .focused($focused)
                    .onSubmit(submit)
                    .onKeyPress(.return, phases: .down) { key in
                        if key.modifiers.contains(.shift) { return .ignored }
                        submit()
                        return .handled
                    }
                    .onAppear { focused = true }
                    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { change in
                        if change.object is ComposerPanel { focused = true }
                    }
                    .layoutPriority(1)
                if state.microphoneOpen {
                    ComposerLevel(model: state.overlay.model)
                }
                Button {
                    let wasRecording = state.listening
                    state.toggleVoiceInput()
                    if wasRecording {
                        focused = false
                        NSApp.deactivate()
                    }
                } label: {
                    Image(systemName: state.liveMuted || !state.microphoneAllowed ? "mic.slash.fill" :
                          state.listening ? "checkmark" : "mic.fill")
                }
                .buttonStyle(ComposerButtonStyle(prominent: state.microphoneOpen))
                .keyboardShortcut("d", modifiers: .command)
                .disabled(!state.microphoneAllowed)
                .accessibilityLabel(state.voiceAction)
                .help(state.microphoneAllowed ? state.voiceAction + " (⌘D)" : "Review Session permissions to use voice")
                if canSend {
                    Button(action: submit) { Image(systemName: "arrow.up") }
                        .buttonStyle(ComposerButtonStyle(prominent: true))
                        .accessibilityLabel("Send request").help("Send request (Return)")
                }
                if state.canStopTask {
                    Button { state.stop() } label: { Image(systemName: "stop.fill") }
                        .buttonStyle(ComposerButtonStyle(stop: true))
                        .accessibilityLabel("Stop task").help("Stop the current task and voice input")
                }
                Button(action: hide) { Image(systemName: "xmark") }
                    .buttonStyle(ComposerButtonStyle())
                    .accessibilityLabel("Hide command bar").help("Hide the bar and keep this session open")
            }
            HStack(spacing: 6) {
                Button(action: state.showSessionPermissions) {
                    Image(systemName: state.accessProblem() == nil ? "lock.fill" : "lock.slash")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 26, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Session permissions").help("Session permissions")
                Button(action: state.accessProblem() == nil ? showDetails : state.showSessionPermissions) {
                    Text(subtitle).font(T.callout).lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(subtitle)
                Menu {
                    Button("Show all controls", action: showDetails)
                    Button("Session permissions…", action: state.showSessionPermissions)
                    Button("Workspaces…") { state.showDesktopTool(.workspaces) }
                    Button("Workflows…") { state.showDesktopTool(.workflows) }
                    Menu("Move command bar") {
                        ForEach(CommandBox.Position.allCases, id: \.self) { slot in
                            Button(slot.rawValue.capitalized) { reposition(slot) }
                        }
                    }
                    Divider()
                    if state.live {
                        Button("Stop Live voice") { state.setLive(false) }
                    } else {
                        Button(state.liveMenuTitle) { state.setLive(true) }.disabled(!state.canStartLive)
                    }
                    if state.canStopTask {
                        Button("Stop task and hide") { state.stop(); hide() }
                    } else {
                        Button("Hide command bar", action: hide)
                    }
                    if state.sessionOpen { Button("End session") { state.endSession() } }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold)).frame(width: 26, height: 22)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More controls")
            }
            .foregroundStyle(P.ink2)
        }
        .foregroundStyle(P.ink)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(width: 406)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: resize)
        .background {
            let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
            if Theme.Accessibility.reduceTransparency { shape.fill(P.surface) }
            else { shape.fill(.regularMaterial).overlay(shape.fill(P.materialTint)) }
            shape.stroke(hovering ? P.hairlineStrong : P.hairline, lineWidth: 1)
        }
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
    }
}

private struct ComposerLevel: View {
    @ObservedObject var model: BuddyModel
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { i in
                Capsule().fill(P.canopy)
                    .frame(width: 2, height: 4 + [7.0, 13, 18, 12, 7][i] * model.micLevel)
            }
        }
        .frame(height: 24).accessibilityHidden(true)
    }
}

private struct ComposerButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var prominent = false
    var stop = false

    func makeBody(configuration: Configuration) -> some View {
        ComposerButton(label: configuration.label, pressed: configuration.isPressed,
                       enabled: enabled, prominent: prominent, stop: stop)
    }
}

private struct ComposerButton: View {
    let label: ButtonStyleConfiguration.Label
    let pressed, enabled, prominent, stop: Bool
    @ViewState private var hovered = false

    var body: some View {
        label.font(.system(size: 13, weight: .semibold))
            .foregroundStyle(stop ? P.surface : P.ink)
            .frame(width: 30, height: 30)
            .background(Circle().fill(stop ? P.ink : prominent ? P.canopy : hovered ? P.hairline : .clear))
            .contentShape(Circle()).opacity(!enabled ? 0.45 : pressed ? 0.65 : 1)
            .onHover { hovered = $0 }
    }
}
