import FreefallClient
import FreefallCore
import SwiftUI

extension SessionAccess.Capability {
    var label: String {
        switch self {
        case .screen: return "Screen sharing"
        case .accessibility: return "Accessibility"
        case .microphone: return "Microphone"
        case .control: return "Computer control"
        case .inputMonitoring: return "Input Monitoring"
        case .memory: return "Task memory"
        case .workspaces: return "Workspace snapshots"
        case .workflows: return "Workflow recording"
        }
    }

    var symbol: String {
        switch self {
        case .screen: return "display"
        case .accessibility: return "accessibility"
        case .microphone: return "mic"
        case .control: return "cursorarrow.click"
        case .inputMonitoring: return "keyboard"
        case .memory: return "brain"
        case .workspaces: return "rectangle.3.group"
        case .workflows: return "record.circle"
        }
    }

    var detail: String {
        switch self {
        case .screen: return "Share the display or your private app."
        case .accessibility: return "Read app text and mask password fields."
        case .microphone: return "Use push to talk and Live voice."
        case .control: return "Click, type and act on your behalf."
        case .inputMonitoring: return "Detect takeover and double Escape."
        case .memory: return "Save and share task context when enabled."
        case .workspaces: return "Inspect and duplicate window layouts."
        case .workflows: return "Observe and repeat steps you review."
        }
    }
}

/// The same controls are available during setup and from the menu bar.
/// Staging a complete set avoids restarting the session for every click.
struct SessionAccessView: View {
    @ObservedObject var state: AppState
    var done: () -> Void = {}
    @ViewState private var draft: SessionAccess?
    private var selection: SessionAccess { draft ?? state.sessionAccess }
    private var changed: Bool { selection != state.sessionAccess }
    private var active: Bool { state.sessionOpen && !state.firstLook }

    private var status: String {
        if state.firstLook { return "Preview" }
        if state.status == .connected { return "Connected · " + state.effectiveMode.title }
        if state.status == .connecting { return "Connecting" }
        return "Next session"
    }

    private var effect: String {
        if !selection.permitsConnection() {
            let status = changed && active ? "Applying will pause sharing." : "Sharing is paused."
            return status + " Freefall needs Screen sharing and Accessibility together to protect password fields."
        }
        if !selection.allows(.inputMonitoring) {
            return "Actions and double Escape are off. Use Stop in the menu bar. Guide and Dry-run are still available."
        }
        if !selection.allows(.control) {
            return "Guide and Dry-run are available. Freefall can explain and point, but cannot click or type."
        }
        return "These choices limit what Freefall can use. Your macOS permissions, selected mode and safety settings still apply."
    }

    private var expiry: String {
        if let date = selection.nextExpiry {
            return "Day ends \(date.formatted(date: .abbreviated, time: .shortened))."
        }
        return "Day ends at local midnight."
    }

    private func duration(_ capability: SessionAccess.Capability) -> Binding<SessionAccess.Duration> {
        Binding(get: { selection.duration(capability) }, set: { value in
            var updated = selection
            updated.set(capability, to: value)
            draft = updated
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield.fill").font(.system(size: 21)).foregroundStyle(P.canopy)
                    .accessibilityHidden(true)
                Text("Session permissions").font(.system(size: 20, weight: .semibold))
                Spacer()
                Circle().fill(active ? P.landed : P.ink3).frame(width: 7, height: 7)
                Text(status).font(T.label).foregroundStyle(P.ink2)
            }
            Text("Session ends on disconnect, End session or quit. \(expiry) Always lasts until you change it.")
                .font(T.callout).foregroundStyle(P.ink2).padding(.top, 9)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(SessionAccess.Capability.allCases, id: \.self) { capability in
                    if capability != .screen { Divider().padding(.leading, 40) }
                    HStack(spacing: 12) {
                        Image(systemName: capability.symbol).font(.system(size: 16, weight: .medium))
                            .foregroundStyle(P.ink2).frame(width: 24).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(capability.label).font(T.headline)
                            Text(capability.detail).font(T.callout).foregroundStyle(P.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityHidden(true)
                        Spacer(minLength: 0)
                        Picker(capability.label, selection: duration(capability)) {
                            ForEach(SessionAccess.Duration.allCases, id: \.self) { value in
                                Text(value.rawValue.capitalized).tag(value)
                            }
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 271)
                        .accessibilityLabel(capability.label)
                        .accessibilityHint(capability.detail)
                        .accessibilityIdentifier("session.\(capability.rawValue)")
                    }
                    .padding(.vertical, 8)
                }
            }
            .padding(.horizontal, 15)
            .background(RoundedRectangle(cornerRadius: 12).fill(P.surface))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(P.hairline, lineWidth: 1))
            .padding(.vertical, 12)
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle").accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(effect).fixedSize(horizontal: false, vertical: true)
                    if changed && active {
                        Text("Applying stops the current task and voice input.").font(T.label).foregroundStyle(P.ink)
                    } else if selection.nextExpiry != nil {
                        Text("When Day expires, Freefall ends the connection.")
                    }
                }
            }
            .font(T.callout).foregroundStyle(P.ink2)
            .frame(minHeight: 48, alignment: .top)
            Divider().padding(.vertical, 12)
            HStack(spacing: 12) {
                if active || state.reconnectAttempt > 0 || state.sessionAccess.hasSessionGrants {
                    Button(active || state.reconnectAttempt > 0 ? "End session" : "Clear session grants", role: .destructive) {
                        draft = nil
                        state.endSession()
                    }
                    .help("Stop sharing and clear all Session permissions. Day and Always stay as set.")
                }
                Spacer()
                if changed {
                    Button("Cancel") { draft = nil }.keyboardShortcut(.cancelAction)
                    Button(active && selection.permitsConnection() ? "Apply and restart" : "Apply") {
                        state.applySessionAccess(selection)
                        draft = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.firstLook)
                } else {
                    if !active && state.onboarded && state.sessionAccess.permitsConnection() && !state.firstLook {
                        Button("Start session") { state.connect() }
                    }
                    Button("Done", action: done).keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
        }
        .foregroundStyle(P.ink)
        .padding(.horizontal, 24).padding(.vertical, 20)
        .frame(width: 682)
        .background(P.surfaceSunken)
        // Never apply a stale set of grants after expiry or a lost connection.
        .onChange(of: state.sessionAccess) { _, _ in draft = nil }
    }
}
