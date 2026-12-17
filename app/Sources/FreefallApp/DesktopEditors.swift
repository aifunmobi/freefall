import AppKit
import FreefallClient
import SwiftUI

struct WorkspaceEditor: View {
    @Binding var workspace: WorkspaceSnapshot
    @ViewState private var focused: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            DesktopLayoutView(snapshot: workspace, focused: focused) { focused = $0 }
            HStack {
                Text("\(workspace.selected.count) of \(workspace.windows.count) windows selected").font(T.headline)
                Spacer()
                if workspace.panes > 0 { Text("\(workspace.panes) terminal panes").font(T.callout).foregroundStyle(P.ink2) }
            }
            ForEach($workspace.windows) { $window in
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 10) {
                        Toggle("Duplicate \(window.app)", isOn: $window.selected)
                            .labelsHidden().toggleStyle(.checkbox).disabled(window.kind == .unsupported)
                        IndexLabel(number: (workspace.windows.firstIndex { $0.id == window.id } ?? 0) + 1)
                        Button {
                            focused = focused == window.id ? nil : window.id
                        } label: {
                            HStack(spacing: 9) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(window.label).font(T.headline).lineLimit(1)
                                    if let display = workspace.displays.first(where: { $0.id == window.display }) {
                                        Text(window.app + "   ·   " + ReplayAction.location(display.frame(for: window.region)))
                                            .font(T.callout).foregroundStyle(P.ink2).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 4)
                                if window.needsReview {
                                    Label(window.kind == .unsupported ? "Layout only" : "Needs review",
                                          systemImage: window.kind == .unsupported ? "eye" : "exclamationmark.circle")
                                        .font(T.caption).foregroundStyle(P.ink2)
                                }
                                Image(systemName: focused == window.id ? "chevron.up" : "chevron.down")
                                    .font(T.caption).foregroundStyle(P.ink2)
                            }
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityHint("Edit window and pane settings")
                    }
                    if focused == window.id {
                        Divider()
                        WindowEditor(window: $window, displays: workspace.displays, operation: .open)
                    }
                }
                .padding(12)
                .background(P.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(focused == window.id ? P.canopy.opacity(0.8) : P.hairlineStrong))
            }
        }
    }
}

struct IndexLabel: View {
    let number: Int
    var body: some View {
        Text("\(number)").font(T.monoStrong).foregroundStyle(P.ink2)
            .frame(minWidth: 18, minHeight: 22).padding(.horizontal, 3)
            .background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 6))
    }
}

struct WorkflowEditor: View {
    @Binding var workflow: RecordedWorkflow
    @ViewState private var focused: UUID?

    private var layout: WorkspaceSnapshot { workflow.arrangement }
    private func add(_ step: WorkflowStep) { workflow.steps.append(step); focused = step.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !layout.windows.isEmpty {
                DesktopLayoutView(snapshot: layout, focused: workflow.steps.first { $0.id == focused }?.window?.id) { id in
                    focused = workflow.steps.first { $0.window?.id == id }?.id
                }
            }
            HStack {
                Text("\(workflow.steps.count) steps").font(T.headline)
                Spacer()
                if workflow.hasPauses {
                    Toggle("Keep recorded pauses", isOn: Binding(get: { workflow.keepPauses == true }, set: { workflow.keepPauses = $0 }))
                        .font(T.callout)
                        .help("Add the observed gaps of 1 second or more to the review. Each pause is capped at 10 minutes.")
                }
                Menu {
                    Button("Open Terminal") {
                        guard let screen = workflow.displays.first else { return }
                        let pane = WorkspacePane(tool: .shell, directory: FileManager.default.homeDirectoryForCurrentUser.path,
                                                 evidence: .user, active: true)
                        let window = WorkspaceWindow(app: "Terminal", bundle: WorkspaceScripts.terminal, kind: .terminal,
                                                     display: screen.id, region: CGRect(x: 0.1, y: 0.1, width: 0.72, height: 0.75),
                                                     panes: [pane])
                        add(.init(kind: .open, window: window))
                    }
                    if !layout.windows.isEmpty {
                        Menu("Move and resize") {
                            ForEach(Array(layout.windows.enumerated()), id: \.offset) { i, window in
                                Button("\(i + 1) · \(window.label)") {
                                    var target = window
                                    target.panes = []; target.layouts = [:]; target.tabs = []; target.page = ""
                                    add(.init(kind: .place, window: target))
                                }
                            }
                        }
                    }
                    Button("Wait") { add(.init(kind: .pause)) }
                    Button("Manual step") { add(.init(kind: .checkpoint)) }
                } label: { Label("Add step", systemImage: "plus") }
                .fixedSize().disabled(workflow.steps.count >= WorkflowRecording.limit)
            }
            ForEach($workflow.steps) { $step in
                if let index = workflow.steps.firstIndex(where: { $0.id == step.id }) {
                    let windowIndex = layout.windows.firstIndex(where: { $0.id == step.window?.id })
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                focused = focused == step.id ? nil : step.id
                            } label: {
                                HStack(spacing: 10) {
                                    IndexLabel(number: index + 1)
                                    Image(systemName: step.kind.symbol).frame(width: 18)
                                        .foregroundStyle(step.kind == .checkpoint ? P.canopy : P.ink2)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(step.kind.title + (windowIndex.map { "   ·   Window \($0 + 1)" } ?? ""))
                                            .font(T.headline)
                                        Text(summary(step)).font(T.callout).lineLimit(1).truncationMode(.middle).foregroundStyle(P.ink2)
                                    }
                                    Spacer(minLength: 4)
                                    if index > 0, workflow.keepPauses == true, let gap = step.recordedPause {
                                        Label("\(gap.formatted()) s", systemImage: "clock")
                                            .font(T.callout).foregroundStyle(P.ink2)
                                            .accessibilityLabel("Wait \(gap.formatted()) seconds first")
                                    }
                                    Image(systemName: focused == step.id ? "chevron.up" : "chevron.down")
                                        .font(T.caption).foregroundStyle(P.ink2)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityHint("Show step details")
                            Menu {
                                Button("Move up") { workflow.steps.swapAt(index, index - 1) }.disabled(index == 0)
                                Button("Move down") { workflow.steps.swapAt(index, index + 1) }.disabled(index + 1 == workflow.steps.count)
                                if step.kind != .checkpoint {
                                    Button("Make manual") {
                                        let detail = step.kind.title + " · " + step.title
                                        step = .init(id: step.id, kind: .checkpoint, message: detail)
                                        focused = step.id
                                    }
                                }
                                Divider()
                                Button("Remove step", role: .destructive) { workflow.steps.remove(at: index) }
                            } label: { Image(systemName: "ellipsis.circle").font(.system(size: 16)) }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .accessibilityLabel("Options for step \(index + 1)")
                        }
                        if focused == step.id {
                            Divider()
                            if index > 0, workflow.keepPauses == true, let interval = Binding($step.recordedPause) {
                                HStack {
                                    Text("Wait before step").font(T.callout)
                                    TextField("Seconds", value: interval, format: .number)
                                        .frame(width: 80).textFieldStyle(.roundedBorder)
                                    Text("seconds").font(T.callout)
                                    Button("Remove pause") { step.recordedPause = nil }
                                }
                            }
                            if let binding = Binding($step.window) {
                                WindowEditor(window: binding, displays: workflow.displays, operation: step.kind)
                            } else if step.kind == .checkpoint {
                                TextField("What do you need to do?", text: $step.message).textFieldStyle(.roundedBorder)
                                Text("Playback waits here until you continue.").font(T.callout).foregroundStyle(P.ink2)
                            } else if step.kind == .pause {
                                HStack {
                                    TextField("Seconds", value: $step.seconds, format: .number)
                                        .frame(width: 90).textFieldStyle(.roundedBorder)
                                    Text("seconds").font(T.callout)
                                }
                            } else if let button = step.button {
                                Text(button.bundle + " · " + button.identifier).font(T.mono).textSelection(.enabled)
                                Text("Replay uses a unique accessible button in the running app.")
                                    .font(T.callout).foregroundStyle(P.ink2)
                            }
                        }
                    }
                    .padding(12)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(focused == step.id ? P.canopy.opacity(0.8) : P.hairlineStrong))
                }
            }
        }
    }

    private func summary(_ step: WorkflowStep) -> String {
        guard let w = step.window else { return step.title }
        if step.kind == .place, let d = workflow.displays.first(where: { $0.id == w.display }) {
            return d.name + "   ·   " + ReplayAction.location(d.frame(for: w.region))
        }
        if let pane = w.panes.first, w.panes.count == 1 {
            return pane.tool.title + "   ·   " + (pane.directory.isEmpty ? "Choose a folder" : pane.directory)
        }
        return step.title
    }
}

struct WindowEditor: View {
    @Binding var window: WorkspaceWindow
    let displays: [WorkspaceDisplay]
    let operation: WorkflowStep.Kind

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !window.note.isEmpty {
                Text(window.note).font(T.callout).fixedSize(horizontal: false, vertical: true).foregroundStyle(P.ink2)
            }
            if let sections = window.sections, !sections.isEmpty, window.kind != .terminal || sections.count > 1 {
                Text("Visible areas   ·   " + sections.map { $0.kind.rawValue }.joined(separator: " · "))
                    .font(T.callout).foregroundStyle(P.ink2)
            }
            if window.kind != .unsupported && (operation == .open || operation == .place) {
                PlacementEditor(window: $window, displays: displays)
            }
            if operation == .focus {
                Text("Bring this new window to the front.").font(T.body)
            } else if operation == .chooseTab {
                Text("Select tab \(window.activeTab + 1) in the copied window.").font(T.body)
            } else if operation != .place {
                switch window.kind {
                case .terminal:
                    if window.terminalTabCount > 1 {
                        Picker("Selected tab", selection: $window.activeTab) {
                            ForEach(Set(window.panes.map(\.tab)).sorted(), id: \.self) { tab in Text("Tab \(tab + 1)").tag(tab) }
                        }.fixedSize()
                    }
                    ForEach($window.panes) { $pane in
                        let index = window.panes.firstIndex { $0.id == pane.id } ?? 0
                        Divider()
                        PaneEditor(pane: $pane, number: index + 1, multiple: window.panes.count > 1)
                    }
                case .document: Text(window.page).font(T.mono).textSelection(.enabled)
                case .finder: FolderField(value: $window.page)
                case .safari, .chrome:
                    ForEach(window.tabs.indices, id: \.self) { i in
                        HStack {
                            Text("Tab \(i + 1)").font(T.label)
                            TextField("Web page", text: $window.tabs[i]).textFieldStyle(.roundedBorder)
                            Button("Select") { window.activeTab = i }.disabled(window.activeTab == i)
                            Button {
                                window.tabs.remove(at: i)
                                if window.activeTab > i { window.activeTab -= 1 }
                                window.activeTab = max(0, min(window.activeTab, window.tabs.count - 1))
                            } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain).accessibilityLabel("Remove tab \(i + 1)")
                        }
                    }
                    Button("Add tab") { window.tabs.append("") }.disabled(window.tabs.count >= 50)
                default: EmptyView()
                }
            }
        }
        .padding(.leading, 4)
    }
}

private struct PlacementEditor: View {
    @Binding var window: WorkspaceWindow
    let displays: [WorkspaceDisplay]

    private func field(_ title: String, key: WritableKeyPath<CGRect, CGFloat>, on display: WorkspaceDisplay) -> some View {
        let points = Binding<Int>(get: {
            Int(display.frame(for: window.region)[keyPath: key].rounded())
        }, set: { value in
            var r = display.frame(for: window.region)
            r[keyPath: key] = CGFloat(min(250_000, max(-250_000, value)))
            if r.width > 0, r.height > 0 { window.region = display.relative(display.frame(for: display.relative(r))) }
        })
        return HStack(spacing: 4) {
            Text(title).font(T.callout).foregroundStyle(P.ink2)
            TextField(title, value: points, format: .number.grouping(.never))
                .font(T.mono).textFieldStyle(.roundedBorder).frame(width: 60)
        }
    }

    var body: some View {
        if let display = displays.first(where: { $0.id == window.display }) {
            HStack(spacing: 10) {
                field("X", key: \.origin.x, on: display)
                field("Y", key: \.origin.y, on: display)
                field("Width", key: \.size.width, on: display)
                field("Height", key: \.size.height, on: display)
                Spacer(minLength: 0)
                Menu("Tile") {
                    Button("Fill display") { window.region = CGRect(x: 0, y: 0, width: 1, height: 1) }
                    ForEach(["Left half", "Right half", "Left third", "Middle third", "Right third"].indices, id: \.self) { i in
                        Button(["Left half", "Right half", "Left third", "Middle third", "Right third"][i]) {
                            let n: CGFloat = i < 2 ? 2 : 3
                            window.region = CGRect(x: CGFloat(i < 2 ? i : i - 2) / n, y: 0, width: 1 / n, height: 1)
                        }
                    }
                    if displays.count > 1 {
                        Divider()
                        ForEach(displays) { d in Button(d.name) { window.display = d.id } }
                    }
                }.fixedSize()
            }
        }
    }
}

private struct PaneEditor: View {
    @Binding var pane: WorkspacePane
    let number: Int
    let multiple: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if multiple {
                    Text("Tab \(pane.tab + 1) · Pane \(number)").font(T.label)
                    if pane.active { Image(systemName: "circle.inset.filled").font(T.caption).accessibilityLabel("Active pane") }
                }
                Picker("Program", selection: Binding(get: { pane.tool }, set: { value in
                    pane.tool = value
                    pane.evidence = .user
                    pane.program = ""
                    pane.arguments = ""
                })) {
                    ForEach(WorkspaceTool.allCases, id: \.self) { tool in Text(tool.title).tag(tool) }
                }.fixedSize()
                Spacer()
                Text(pane.evidence.rawValue).font(T.callout).foregroundStyle(P.ink2)
            }
            if pane.tool == .custom { TextField("Executable name or path", text: $pane.program).textFieldStyle(.roundedBorder) }
            FolderField(value: $pane.directory)
            if pane.tool != .unknown && pane.tool != .shell {
                TextField("Optional arguments", text: $pane.arguments).textFieldStyle(.roundedBorder)
                Text("Quote spaces in an argument. Saved arguments are visible in the local file. Leave out secrets.")
                    .font(T.caption).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct FolderField: View {
    @Binding var value: String
    var body: some View {
        HStack {
            TextField("Absolute folder path", text: $value).textFieldStyle(.roundedBorder)
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.allowsMultipleSelection = false
                if value.hasPrefix("/") { panel.directoryURL = URL(fileURLWithPath: value) }
                if panel.runModal() == .OK, let folder = panel.url { value = folder.path }
            }
        }
    }
}
