import FreefallClient
import SwiftUI

/// A projection of the saved display and pane frames. No screenshots or
/// terminal contents are needed to preview an existing item.
struct DesktopLayoutView: View {
    let snapshot: WorkspaceSnapshot
    var focused: UUID? = nil
    var select: (UUID) -> Void = { _ in }
    private var displays: [WorkspaceDisplay] {
        snapshot.displays.filter { display in snapshot.windows.contains { $0.display == display.id } }
    }

    var body: some View {
        if !displays.isEmpty {
            HStack(spacing: 18) {
                ForEach(displays) { display in
                    VStack(spacing: 7) {
                        DesktopMap(display: display, windows: snapshot.windows, focused: focused, select: select)
                            .aspectRatio(display.visible.width / max(1, display.visible.height), contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        Text("\(display.name)   ·   \(Int(display.visible.width)) × \(Int(display.visible.height)) pt")
                            .font(T.caption).foregroundStyle(P.ink2).lineLimit(1)
                    }
                }
            }
            .frame(height: 184)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14).padding(.horizontal, 20)
            .background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

private struct DesktopMap: View {
    let display: WorkspaceDisplay
    let windows: [WorkspaceWindow]
    let focused: UUID?
    let select: (UUID) -> Void

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 9).fill(P.stratos)
                ForEach(Array(windows.enumerated()), id: \.offset) { index, w in
                    if w.display == display.id {
                        let r = w.region
                        let width = max(4, size.width * r.width - 3)
                        let height = max(4, size.height * r.height - 3)
                        Button { select(w.id) } label: {
                            MiniatureWindow(window: w, number: index + 1, highlighted: focused == w.id)
                                .frame(width: width, height: height)
                                .opacity(w.selected ? 1 : 0.48)
                        }
                        .buttonStyle(.plain)
                        .position(x: r.midX * size.width, y: r.midY * size.height)
                        .zIndex(focused == w.id ? 1 : 0)
                        .help(w.label)
                        .accessibilityLabel("Window \(index + 1), \(w.label)")
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(P.ink.opacity(0.25), lineWidth: 1))
        }
    }
}

private struct MiniatureWindow: View {
    let window: WorkspaceWindow
    let number: Int
    let highlighted: Bool
    private func tint(_ tool: WorkspaceTool) -> Color {
        switch tool {
        case .claude: return P.canopy
        case .codex: return P.landed
        case .gemini: return P.sky
        case .unknown: return P.hold
        default: return .white
        }
    }

    private var active: [WorkspacePane] { window.panes.filter { $0.tab == window.activeTab } }

    var body: some View {
        GeometryReader { bounds in
            VStack(alignment: .leading, spacing: 0) {
                if bounds.size.height > 29 {
                    HStack(spacing: 4) {
                        Text("\(number)").font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                        if bounds.size.width > 58 {
                            Text(window.kind == .terminal ? "Terminal" : window.app)
                                .font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.83))
                        }
                    }
                    .padding(.horizontal, 6).frame(maxWidth: .infinity, minHeight: 17, alignment: .leading)
                    .background(.white.opacity(0.13))
                }
                GeometryReader { inner in
                    let size = inner.size
                    if window.kind == .terminal {
                        ForEach(active) { pane in
                            let r = pane.region
                            let w = max(1, r.width * size.width - 1), h = max(1, r.height * size.height - 1)
                            ZStack {
                                Rectangle().fill(tint(pane.tool).opacity(pane.active ? 0.13 : 0.045))
                                if h > 16 && w > 26 {
                                    VStack(spacing: 5) {
                                        if w > 54 && h > 48 {
                                            Image(systemName: pane.tool == .shell ? "terminal" : "chevron.left.forwardslash.chevron.right")
                                                .font(.system(size: 12, weight: .semibold)).foregroundStyle(tint(pane.tool))
                                        }
                                        Text(pane.tool == .unknown ? "?" : pane.tool.title)
                                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                                            .lineLimit(1).minimumScaleFactor(0.78).foregroundStyle(.white).padding(.horizontal, 3)
                                    }
                                }
                            }
                            .frame(width: w, height: h)
                            .position(x: size.width * r.midX, y: size.height * r.midY)
                        }
                    } else if let sections = window.sections, !sections.isEmpty {
                        ForEach(sections.indices, id: \.self) { i in
                            let section = sections[i]
                            let r = section.region
                            let w = max(1, r.width * size.width - 1), h = max(1, r.height * size.height - 1)
                            ZStack {
                                Rectangle().fill(P.sky.opacity(0.18))
                                if h > 16 && w > 34 {
                                    Text(section.kind.rawValue).font(.system(size: 9)).foregroundStyle(.white)
                                }
                            }.frame(width: w, height: h).position(x: r.midX * size.width, y: r.midY * size.height)
                        }
                    } else if size.width > 34 && size.height > 24 {
                        Image(systemName: window.kind == .finder ? "folder" : (window.kind == .unsupported ? "macwindow" : "globe"))
                            .frame(maxWidth: .infinity, maxHeight: .infinity).foregroundStyle(.white.opacity(0.8))
                    }
                }
            }
            .lineLimit(1)
        }
        .background(Color(red: 0.14, green: 0.16, blue: 0.21))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(highlighted ? P.canopy : .white.opacity(0.42),
                                                              lineWidth: highlighted ? 2.5 : 0.8))
        .shadow(color: .black.opacity(0.24), radius: 2, y: 1)
    }
}
