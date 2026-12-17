import AppKit
import FreefallClient
import SwiftUI

private struct DesktopPrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(enabled ? P.stratos : P.ink2)
            .padding(.horizontal, 12).frame(minHeight: 30)
            .background(RoundedRectangle(cornerRadius: 9).fill(enabled ? (configuration.isPressed ? P.canopyHi : P.canopy) : P.hairline))
            .contentShape(RoundedRectangle(cornerRadius: 9))
    }
}

struct DesktopLibraryView: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: DesktopController
    let tool: DesktopTool
    @ViewState private var pending: (() -> Void)?
    @ViewState private var confirmDiscard = false
    @ViewState private var askDelete = false
    @ViewState private var optionsOpen = false

    private var capturing: Bool { tool == .workspaces }
    private var other: DesktopTool { capturing ? .workflows : .workspaces }
    private var selected: UUID? { capturing ? model.workspace?.id : model.workflow?.id }
    private var canEdit: Bool { selected != nil && !model.busy && model.review == nil }
    private var name: Binding<String> {
        Binding(get: { capturing ? (model.workspace?.name ?? "") : (model.workflow?.name ?? "") },
                set: { if capturing { model.workspace?.name = $0 } else { model.workflow?.name = $0 } })
    }

    var body: some View {
        Group {
            if let plan = model.review, plan.tool == tool {
                DesktopReviewView(state: state, model: model, plan: plan)
            } else {
                HStack(spacing: 0) {
                    sidebar.frame(width: 205).background(P.surfaceSunken)
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        header
                        Divider()
                        if let job = model.activity, job.tool == tool {
                            DesktopActivityView(model: model, activity: job)
                        } else {
                            editor
                            Divider()
                            footer
                        }
                    }
                    .background(P.surface)
                }
            }
        }
        .frame(minWidth: 816, idealWidth: 960, maxWidth: .infinity, minHeight: 540, idealHeight: 658, maxHeight: .infinity)
        .foregroundStyle(P.ink)
        .background(P.surface)
        .alert("Discard unsaved changes?", isPresented: $confirmDiscard) {
            Button("Cancel", role: .cancel) { pending = nil }
            Button("Discard", role: .destructive) { let action = pending; pending = nil; action?() }
        } message: { Text("The current draft has unsaved changes. Saved items stay on this Mac.") }
        .alert("Delete this saved item?", isPresented: $askDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { model.remove(tool) }
        } message: { Text("This removes the local copy of “\(name.wrappedValue)”.") }
    }

    private func replace(_ action: @escaping () -> Void) {
        guard !model.busy && model.review == nil else { return }
        if model.changed(tool) { pending = action; confirmDiscard = true }
        else { action() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: tool.symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(P.canopy)
                Text(tool.label).font(.system(size: 17, weight: .semibold))
            }.padding(.horizontal, 17).padding(.vertical, 20)
            Button {
                replace { if capturing { model.capture() } else { model.record() } }
            } label: {
                Label(capturing ? "Capture workspace" : "Record workflow", systemImage: capturing ? "viewfinder" : "record.circle")
                    .font(T.headline).frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(DesktopPrimaryButton())
            .disabled(model.busy || model.review != nil || model.blocker(tool) != nil)
            .padding(.horizontal, 11)
            .accessibilityIdentifier(capturing ? "desktop.capture" : "desktop.record")
            HStack {
                Text("Saved on this Mac").font(T.label).foregroundStyle(P.ink2)
                Spacer()
                Button { model.load(force: true) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain).foregroundStyle(P.ink2).help("Reload saved items").accessibilityLabel("Reload saved items")
                    .disabled(model.busy)
            }
            .padding(.horizontal, 17).padding(.top, 24).padding(.bottom, 7)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if capturing {
                        ForEach(model.contents.workspaces) { item in
                            entry(item.id, name: item.name, detail: "\(item.selected.count) windows · \(item.panes) panes") {
                                model.workspace = item
                            }
                        }
                    } else {
                        ForEach(model.contents.workflows) { item in
                            entry(item.id, name: item.name, detail: "\(item.steps.count) steps · \(item.modified.formatted(date: .abbreviated, time: .omitted))") {
                                model.workflow = item
                            }
                        }
                    }
                    if capturing ? model.contents.workspaces.isEmpty : model.contents.workflows.isEmpty {
                        Text(capturing ? "Your saved layouts will appear here." : "Your saved workflows will appear here.")
                            .font(T.callout).fixedSize(horizontal: false, vertical: true).foregroundStyle(P.ink2)
                            .padding(.horizontal, 8).padding(.top, 5)
                    }
                }.padding(.horizontal, 9)
            }
            .disabled(model.busy || model.review != nil)
            if !capturing {
                sideButton("Three-terminal example", symbol: "terminal") { replace { model.example() } }
                    .disabled(model.busy || model.review != nil)
            }
            Divider().padding(.vertical, 9)
            sideButton("Open \(other.label)", symbol: other.symbol) { state.showDesktopTool(other) }
            sideButton("Session permissions", symbol: "lock.shield") { state.showSessionPermissions() }
            HStack(spacing: 6) {
                Image(systemName: "lock.fill").font(.system(size: 10))
                Text(state.sessionOpen ? "Model sharing paused" : "Local only").font(T.caption)
            }
            .foregroundStyle(P.ink2).padding(.horizontal, 17).padding(.top, 13).padding(.bottom, 17)
        }
    }

    private func sideButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol).frame(width: 14)
                Text(title).font(T.callout)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 7).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func entry(_ id: UUID, name: String, detail: String, action: @escaping () -> Void) -> some View {
        Button {
            if selected == id && !model.changed(tool) { return }
            replace { model.clearMessage(); action() }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).lineLimit(2).font(T.headline).multilineTextAlignment(.leading)
                Text(detail).font(T.caption).foregroundStyle(P.ink2).lineLimit(1)
            }
            .padding(.horizontal, 9).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected == id ? P.canopySoft : .clear))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var header: some View {
        HStack(spacing: 12) {
            if selected == nil {
                Text(capturing ? "Capture a workspace" : "Record a workflow").font(.system(size: 20, weight: .semibold))
            } else {
                TextField(capturing ? "Workspace name" : "Workflow name", text: name)
                    .font(.system(size: 19, weight: .semibold)).textFieldStyle(.plain)
                    .disabled(!canEdit).accessibilityLabel("Name")
                if model.changed(tool) { Text("Unsaved").font(T.caption).foregroundStyle(P.ink2) }
            }
            Spacer(minLength: 0)
            if model.saved(tool) {
                Button { askDelete = true } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain).help("Delete").accessibilityLabel("Delete").disabled(!canEdit)
            }
            Button { optionsOpen.toggle() } label: {
                Label("Options", systemImage: "slider.horizontal.3")
            }
            .disabled(model.busy)
            .popover(isPresented: $optionsOpen, arrowEdge: .bottom) {
                DesktopScopeView(state: state, model: model, tool: tool)
            }
        }
        .padding(.horizontal, 22).frame(height: 62)
    }

    private var editor: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let reason = model.blocker(tool) {
                    HStack(spacing: 10) {
                        Image(systemName: "lock").foregroundStyle(P.ink2)
                        Text(reason).font(T.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if let link = model.systemSettingsLink(tool) {
                            Button("Open System Settings…") { PermissionsModel.open(link) }
                        } else {
                            Button("Permissions…") { state.showSessionPermissions() }
                        }
                    }
                    .padding(12).background(P.canopySoft, in: RoundedRectangle(cornerRadius: 10))
                }
                if capturing, let binding = Binding($model.workspace) {
                    WorkspaceEditor(workspace: binding).id(binding.wrappedValue.id).disabled(!canEdit)
                } else if !capturing, let binding = Binding($model.workflow) {
                    WorkflowEditor(workflow: binding).id(binding.wrappedValue.id).disabled(!canEdit)
                } else {
                    DesktopIntroduction(tool: tool)
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 17)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if !model.issue.isEmpty {
                Label(model.issue, systemImage: "exclamationmark.triangle")
                    .font(T.callout).foregroundStyle(P.ink).textSelection(.enabled)
            } else if !model.info.isEmpty {
                Text(model.info).font(T.callout).foregroundStyle(P.ink2)
            } else {
                Text(capturing ? "Only selected windows will be saved or duplicated." : "Review the exact steps before every run.")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
            Spacer(minLength: 0)
            if selected != nil {
                Button("Save") { model.save(tool) }
                    .keyboardShortcut("s", modifiers: .command).disabled(!canEdit || !model.changed(tool))
                Button("Review & \(tool.action.lowercased())…") { model.prepare(tool) }
                    .buttonStyle(DesktopPrimaryButton()).disabled(!canEdit)
                    .accessibilityIdentifier("desktop.review")
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 22).padding(.vertical, 14)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct DesktopIntroduction: View {
    let tool: DesktopTool
    private var capture: Bool { tool == .workspaces }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 18) {
                ForEach(0..<3, id: \.self) { i in
                    if !capture && i > 0 {
                        Image(systemName: "arrow.right").foregroundStyle(P.ink3).font(.system(size: 15, weight: .semibold))
                    }
                    VStack(spacing: 8) {
                        Image(systemName: capture ? ["rectangle.split.2x1", "terminal", "rectangle.split.1x2"][i] :
                                ["macwindow.badge.plus", "terminal", "rectangle.3.group"][i])
                            .font(.system(size: 38, weight: .light))
                        if !capture { Text(["Open", "Launch", "Arrange"][i]).font(T.label) }
                    }
                    .foregroundStyle(i == 1 ? P.canopy : P.ink2)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 126)
            .background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)
            Text(capture ? "Keep the layout you have now" : "Show Freefall the steps in order")
                .font(.system(size: 17, weight: .semibold))
            VStack(alignment: .leading, spacing: 13) {
                instruction(1, capture ? "Arrange your windows and choose Capture workspace." :
                                "Choose Record workflow. Wait for the recording indicator before you start.")
                instruction(2, capture ? "Review the apps, tabs, folders and tools Freefall finds in each Terminal pane." :
                                "Open Terminal windows, launch tools and arrange them. Choose Finish recording in the menu bar.")
                instruction(3, capture ? "Select the windows you want. Save the layout or review a new copy." :
                                "Check the steps, add any missing arguments, then save or replay.")
            }
            Divider()
            Text(capture ? "Copies start fresh. Terminal scrollback, unsaved work and chat history stay in the original windows." :
                    "Freefall observes changes on screen. It doesn’t record keystrokes, passwords or your clipboard. Brief actions may need a manual step.")
                .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func instruction(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            IndexLabel(number: n)
            Text(text).font(T.body).lineSpacing(2).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
        }
    }
}

private struct DesktopScopeView: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: DesktopController
    let tool: DesktopTool
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("What to observe").font(.system(size: 15, weight: .semibold))
            Text(state.captureMode == .app ? "Private mode · \(state.sharedApp ?? "Choose an app")" :
                    "Visible windows on all displays in this Space").font(T.callout).foregroundStyle(P.ink2)
            let options = tool == .workspaces ? $model.workspaceOptions : $model.workflowOptions
            Toggle("Include saved TextEdit and Preview files", isOn: options.includeDocuments)
            Text("Reopens supported files in a separate instance. The windows share the same file on disk.")
                .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            Toggle("Include Chrome and Safari tabs", isOn: options.includeWeb)
            Text("Saves eligible web addresses, including page paths. Close private Safari windows first. Queries and fragments are skipped.")
                .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            if tool == .workflows {
                Divider()
                Picker("Native button clicks", selection: $model.buttonApp) {
                    Text("Off").tag("")
                    ForEach(AppState.shareableApps().filter { name in
                        guard let id = Apps.find(name)?.bundleIdentifier else { return false }
                        return WorkflowButton.allowedApp(id) && (state.captureMode != .app || name == state.sharedApp)
                    }, id: \.self) { name in Text(name).tag(name) }
                }
                Text("Optional for one app. Only named, identified buttons can replay. Check any manual steps.")
                    .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Button("Manage macOS Automation access…") { PermissionsModel.open("Privacy_Automation") }
                .buttonStyle(LinkButton())
            Text("macOS may request Automation access. Terminal and Finder information stays on this Mac.")
                .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(19).frame(width: 330)
    }
}

private struct DesktopActivityView: View {
    @ObservedObject var model: DesktopController
    let activity: DesktopController.Activity

    var body: some View {
        VStack(spacing: 16) {
            if activity == .recording {
                Image(systemName: "record.circle.fill").font(.system(size: 38)).foregroundStyle(P.cutaway)
            } else if model.manual != nil {
                Image(systemName: "hand.raised").font(.system(size: 34)).foregroundStyle(P.canopy)
            } else { ProgressView().controlSize(.large) }
            Text(model.manual == nil ? activity.label : "Manual step").font(.system(size: 21, weight: .semibold))
            if let manual = model.manual {
                Text(manual).font(T.body).textSelection(.enabled)
            } else if activity == .recording {
                Text("\(model.count) steps recorded").font(T.headline)
                Text(model.lastStep.isEmpty ? "Open or rearrange your windows now." : model.lastStep).font(T.body).lineLimit(2)
                Text("You can also finish from Freefall’s menu in the menu bar.").font(T.callout).foregroundStyle(P.ink2)
            } else if case .running(_, let index, let total) = activity {
                ProgressView(value: Double(index + 1), total: Double(total)).frame(width: 230)
                Text("Move your pointer or press Escape to stop.").font(T.callout).foregroundStyle(P.ink2)
            } else if activity == .baseline {
                Text("Wait until the recording indicator appears.").font(T.body)
            } else {
                Text("Checking visible windows and terminal panes on this Mac.").font(T.body)
            }
            HStack {
                Button(activity == .recording ? "Discard" : "Stop") { model.cancel() }
                if activity == .recording {
                    Button("Finish recording") { model.stopRecording() }.buttonStyle(.borderedProminent)
                } else if model.manual != nil {
                    Button("Continue") { model.resume() }.buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.large)
        }
        .multilineTextAlignment(.center)
        .padding(25).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DesktopReviewView: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: DesktopController
    let plan: DesktopReplay

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "checklist").font(.system(size: 22)).foregroundStyle(P.canopy)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Review “\(plan.name)”").font(.system(size: 20, weight: .semibold)).lineLimit(1)
                    Text("\(plan.actions.count) steps · \(state.effectiveMode.title) · Approval applies to this run only")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
                Spacer()
                Button("Session permissions…") { state.showSessionPermissions() }
            }
            .padding(.horizontal, 26).padding(.vertical, 19)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    ForEach(plan.notices, id: \.self) { notice in
                        Label(notice, systemImage: "exclamationmark.circle").font(T.body)
                    }
                    ForEach(Array(plan.actions.enumerated()), id: \.offset) { i, action in
                        HStack(alignment: .top, spacing: 12) {
                            IndexLabel(number: i + 1)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(action.title).font(T.headline)
                                if !action.detail.isEmpty {
                                    Text(action.detail).font(.system(size: 12, design: .monospaced))
                                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                }
                                if let command = action.tmuxCommand {
                                    DisclosureGroup("Exact tmux command") {
                                        Text(command).font(T.mono).textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }.font(T.callout)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        if i + 1 < plan.actions.count { Divider().padding(.leading, 36) }
                    }
                }
                .padding(26)
            }
            Divider()
            HStack(spacing: 12) {
                let reason = model.runBlocker(plan)
                Text(reason ?? "New windows come to the front. Commands use your Mac account. Apps may connect to their services. Stop leaves completed steps in place.")
                    .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Cancel") { model.dismissReview() }.keyboardShortcut(.cancelAction)
                Button(plan.tool == .workspaces ? "Duplicate once" : "Replay once") { model.approve(plan.id) }
                    .buttonStyle(DesktopPrimaryButton()).disabled(reason != nil)
                    .accessibilityIdentifier("desktop.approveOnce")
            }
            .controlSize(.large)
            .padding(.horizontal, 26).padding(.vertical, 17)
        }
    }
}
