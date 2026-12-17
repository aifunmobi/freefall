import Foundation
import FreefallCore

enum DesktopTool: String, CaseIterable, Sendable {
    case workspaces, workflows
    var label: String { self == .workspaces ? "Workspaces" : "Workflows" }
    var capability: SessionAccess.Capability { self == .workspaces ? .workspaces : .workflows }
    var action: String { self == .workspaces ? "Duplicate" : "Replay" }
    var symbol: String { self == .workspaces ? "rectangle.3.group" : "record.circle" }
}

struct ReplayTarget: Hashable, Sendable {
    let number: Int
    let bundle: String
    var label: String {
        let app: String
        switch bundle {
        case WorkspaceScripts.terminal: app = "Terminal"
        case WorkspaceScripts.safari: app = "Safari"
        case WorkspaceScripts.chrome: app = "Chrome"
        case WorkspaceScripts.finder: app = "Finder"
        case DesktopInspection.textEdit: app = "TextEdit"
        case DesktopInspection.preview: app = "Preview"
        default: app = bundle
        }
        return "\(app) \(number)"
    }
}

/// Immutable, single-use instructions. The same values generate both the
/// human review and the actual operations. No saved AppleScript or pixel
/// target, and no re-reading the editor between approval and playback.
enum ReplayAction: Equatable, Sendable {
    case terminal(ReplayTarget, CGRect, TerminalLaunch)
    case appendTab(ReplayTarget, Int, TerminalLaunch)
    case launch(ReplayTarget, Int, TerminalLaunch)
    case selectTab(ReplayTarget, Int)
    case place(ReplayTarget, CGRect)
    case focus(ReplayTarget)
    case finder(ReplayTarget, CGRect, String)
    case document(ReplayTarget, CGRect, String)
    case folder(ReplayTarget, String)
    case browser(ReplayTarget, CGRect, [String], Int)
    case tabs(ReplayTarget, Int, [String], Int)
    case navigate(ReplayTarget, WorkspaceNavigation)
    case button(WorkflowButton)
    case pause(Double)
    case checkpoint(String)

    var bundle: String? {
        switch self {
        case .terminal(let t, _, _), .appendTab(let t, _, _), .launch(let t, _, _), .selectTab(let t, _),
             .focus(let t), .place(let t, _), .finder(let t, _, _), .document(let t, _, _), .folder(let t, _),
             .browser(let t, _, _, _), .tabs(let t, _, _, _), .navigate(let t, _):
            return t.bundle
        case .button(let button): return button.bundle
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .terminal(let t, _, _), .finder(let t, _, _), .document(let t, _, _), .browser(let t, _, _, _): return "Open \(t.label)"
        case .launch(let t, let i, _): return "Run in \(t.label) · Tab \(i + 1)"
        case .appendTab(let t, let i, _): return "Add tab \(i + 1) in \(t.label)"
        case .selectTab(let t, let i): return "Select tab \(i + 1) in \(t.label)"
        case .focus(let t): return "Bring \(t.label) to the front"
        case .place(let t, _): return "Move and resize \(t.label)"
        case .folder(let t, _): return "Change folder in \(t.label)"
        case .navigate(let t, let change): return "Navigate in \(t.label) · Tab \(change.index + 1)"
        case .tabs(let t, _, _, _): return "Update \(t.label)"
        case .button(let button): return "Press “\(button.name)” in \(button.app)"
        case .pause(let duration): return "Wait \(duration.formatted()) seconds"
        case .checkpoint: return "Pause for a manual step"
        }
    }

    static func location(_ r: CGRect) -> String {
        "\(Int(r.width)) × \(Int(r.height)) pt at (\(Int(r.minX)), \(Int(r.minY)))"
    }

    var detail: String {
        func command(_ launch: TerminalLaunch) -> String {
            if launch.socket == nil { return launch.command }
            return launch.details.enumerated().map { "Pane \($0.offset + 1)   \($0.element)" }.joined(separator: "\n")
        }
        switch self {
        case .terminal(_, let r, let plan): return Self.location(r) + "\n" + command(plan)
        case .launch(_, _, let plan), .appendTab(_, _, let plan): return command(plan)
        case .selectTab, .pause, .focus: return ""
        case .place(_, let r): return Self.location(r)
        case .finder(_, let r, let path), .document(_, let r, let path): return Self.location(r) + "\n" + path
        case .folder(_, let path): return path
        case .browser(_, let r, let urls, let selected):
            return ([Self.location(r)] + urls + ["Select tab \(selected + 1)"]).joined(separator: "\n")
        case .navigate(_, let change):
            return "From \(change.from)\nTo \(change.to)\nSelect tab \(change.index + 1)"
        case .tabs(_, _, let urls, let selected): return (urls + ["Select tab \(selected + 1)"]).joined(separator: "\n")
        case .button(let button): return "Existing app · \(button.bundle)\nButton · \(button.identifier)"
        case .checkpoint(let message): return message
        }
    }

    var folders: [String] {
        switch self {
        case .terminal(_, _, let plan), .launch(_, _, let plan), .appendTab(_, _, let plan): return plan.folders
        case .finder(_, _, let path), .folder(_, let path): return [path]
        default: return []
        }
    }

    var programs: [String] {
        switch self {
        case .terminal(_, _, let plan), .launch(_, _, let plan), .appendTab(_, _, let plan): return plan.programs
        default: return []
        }
    }

    var tmuxCommand: String? {
        switch self {
        case .terminal(_, _, let plan), .launch(_, _, let plan), .appendTab(_, _, let plan):
            return plan.socket == nil ? nil : plan.command
        default: return nil
        }
    }
}

struct DesktopReplay: Identifiable, Equatable, Sendable {
    let id = UUID()
    let tool: DesktopTool
    let name: String
    let displays: [WorkspaceDisplay]
    let actions: [ReplayAction]
    let notices: [String]

    var needsControl: Bool { actions.contains { $0.bundle != nil } }

    var programs: Set<String> { Set(actions.flatMap(\.programs)) }
    var missing: [String] { programs.filter { !$0.hasPrefix("/") }.sorted() }

    struct Checks {
        var resolve: (String) -> String? = WorkspaceProcess.executable
        var exists = WorkspaceSafety.folderExists
        var supportsTabs = WorkspaceScripts.supportsNewTabs
        var tmux = WorkspaceProcess.tmux
    }

    static func prepare(_ snapshot: WorkspaceSnapshot, on displays: [WorkspaceDisplay], checks: Checks = .init()) throws -> Self {
        let selected = snapshot.selected
        guard !selected.isEmpty else { throw WorkspaceProblem("Select a window to duplicate.") }
        let steps = selected.map { WorkflowStep(kind: .open, window: $0) }
        let contents = RecordedWorkflow(name: snapshot.name, displays: snapshot.displays, steps: steps)
        return try prepare(contents, on: displays, checks: checks, tool: .workspaces)
    }

    static func prepare(_ workflow: RecordedWorkflow, on displays: [WorkspaceDisplay], checks: Checks = .init(),
                        tool: DesktopTool = .workflows) throws -> Self {
        guard !displays.isEmpty, !workflow.steps.isEmpty, workflow.steps.count <= WorkflowRecording.limit,
              WorkspaceSafety.clean(workflow.name, max: 160) else {
            throw WorkspaceProblem("Give the plan a name and include 1 to \(WorkflowRecording.limit) steps.")
        }
        let invalid = WorkspaceProblem("A step does not match a preceding window. Check the step order and app.")
        let invalidTab = WorkspaceProblem("A Terminal tab changed or is missing. Check tab numbers and the step order.")
        let webError = WorkspaceProblem("Check every browser tab. Only HTTP(S) pages without credentials, queries or fragments can open.")
        var actions: [ReplayAction] = [], notices: [String] = []
        var windows: [UUID: ReplayTarget] = [:]
        var tabs: [UUID: [ReplayTarget]] = [:]
        var shells: [ReplayTarget: Set<Int>] = [:]
        var pages: [ReplayTarget: WorkspaceWindow] = [:]
        var tabCount = 0, windowCount = 0

        func warn(_ text: String) {
            if !notices.contains(text) { notices.append(text) }
        }
        func allocate(_ bundle: String) throws -> ReplayTarget {
            windowCount += 1
            guard windowCount <= 100 else { throw WorkspaceProblem("Use at most 100 new windows in a run.") }
            return ReplayTarget(number: windowCount, bundle: bundle)
        }
        func location(_ window: WorkspaceWindow) throws -> CGRect {
            guard WorkspaceSafety.hasUsableGeometry(window.region) else { throw WorkspaceProblem("Check the recorded window position.") }
            let display = displays.first(where: { $0.id == window.display }) ?? displays[0]
            if workflow.displays.first(where: { $0.id == window.display }) != display {
                warn("A display changed. These positions have been fitted to \(display.name).")
            }
            let frame = display.frame(for: window.region)
            _ = try WorkspaceScripts.bounds(frame)
            return frame
        }
        func terminalPlan(_ w: WorkspaceWindow, index: Int, target: ReplayTarget, tab: Int) throws -> TerminalLaunch {
            let panes = w.panes.filter { $0.tab == index }
            let plan = try TerminalLaunch.make(panes: panes, layout: w.layouts[index], tmux: checks.tmux, resolve: checks.resolve, validateFolder: checks.exists)
            _ = try WorkspaceScripts.literal(plan.command)
            if w.layouts[index] != nil, tool == .workflows {
                warn("Each tmux tab opens with its final recorded pane layout. Intermediate splits are combined.")
            }
            if panes.contains(where: { $0.evidence == .vision }) {
                warn("Some programs were identified from screen labels. Check their names carefully.")
            }
            if plan.socket == nil, panes.first?.tool == .shell { shells[target, default: []].insert(tab) }
            else { shells[target]?.remove(tab) }
            return plan
        }
        func openTab(_ w: WorkspaceWindow, index: Int, original: ReplayTarget) throws {
            guard index == (tabs[w.id]?.count ?? 0), index < 50 else { throw invalidTab }
            tabCount += 1
            guard tabCount <= 300 else { throw WorkspaceProblem("Use at most 300 terminal tabs in a run.") }
            let separate = index > 0 && !checks.supportsTabs
            if separate { warn("This version of Terminal opens each tab in a separate window.") }
            let target = try separate ? allocate(w.bundle) : original
            let plan = try terminalPlan(w, index: index, target: target, tab: separate ? 0 : index)
            if index == 0 || separate { actions.append(.terminal(target, try location(w), plan)) }
            else { actions.append(.appendTab(target, index, plan)) }
            tabs[w.id, default: []].append(target)
        }
        func validatePages(_ w: WorkspaceWindow) throws {
            guard w.tabs.indices.contains(w.activeTab), w.tabs.count <= 50,
                  w.tabs.allSatisfy({ WorkspaceSafety.webPage($0) == $0 }) else { throw webError }
        }
        func validateFolder(_ path: String) throws {
            guard WorkspaceSafety.clean(path), path.hasPrefix("/"), checks.exists(path) else {
                throw WorkspaceProblem("A Finder folder no longer exists. Update it before running.")
            }
        }
        for step in workflow.steps {
            if workflow.keepPauses == true, !actions.isEmpty, let pause = step.recordedPause {
                guard pause.isFinite, (1...600).contains(pause) else {
                    throw WorkspaceProblem("A recorded pause is invalid. Turn off recorded pauses or adjust the delay.")
                }
                actions.append(.pause(pause))
            }
            switch step.kind {
            case .checkpoint:
                guard WorkspaceSafety.clean(step.message) else { throw WorkspaceProblem("Write an instruction for each manual step.") }
                actions.append(.checkpoint(step.message))
                continue
            case .pause:
                guard step.seconds.isFinite, (0.1...600).contains(step.seconds) else { throw WorkspaceProblem("Wait times range from 0.1 to 600 seconds.") }
                actions.append(.pause(step.seconds))
                continue
            case .button:
                guard let button = step.button, button.eligible else { throw WorkspaceProblem("A button requires manual review. Replace it with a manual step.") }
                actions.append(.button(button))
                continue
            default: break
            }
            guard let w = step.window, let expected = w.scriptBundle, w.bundle == expected else { throw invalid }
            if step.kind == .open {
                guard windows[w.id] == nil else { throw invalid }
                let target = try allocate(w.bundle)
                windows[w.id] = target
                switch w.kind {
                case .terminal:
                    let indices = Set(w.panes.map(\.tab)).sorted()
                    guard indices == Array(0..<indices.count), indices.contains(w.activeTab),
                          Set(w.layouts.keys).isSubset(of: indices) else { throw invalidTab }
                    for index in indices { try openTab(w, index: index, original: target) }
                    if indices.count > 1 {
                        guard let t = tabs[w.id]?[w.activeTab] else { throw invalidTab }
                        actions.append(.selectTab(t, checks.supportsTabs ? w.activeTab : 0))
                    }
                case .document:
                    guard DesktopInspection.eligible(w.page, in: w.bundle) else {
                        throw WorkspaceProblem("A saved document is unavailable or unsupported. Deselect it before running.")
                    }
                    warn("Documents reopen in a new app instance. Both windows refer to the same file on disk.")
                    actions.append(.document(target, try location(w), w.page))
                case .finder:
                    try validateFolder(w.page)
                    actions.append(.finder(target, try location(w), w.page))
                case .safari, .chrome:
                    try validatePages(w)
                    actions.append(.browser(target, try location(w), w.tabs, w.activeTab))
                    pages[target] = w
                default: throw invalid
                }
                continue
            }
            guard let target = windows[w.id], target.bundle == w.bundle else { throw invalid }
            switch step.kind {
            case .focus:
                guard w.kind != .document else { throw invalid }
                if w.kind == .terminal, !checks.supportsTabs, let targets = tabs[w.id] {
                    guard targets.indices.contains(w.activeTab) else { throw invalidTab }
                    actions.append(.focus(targets[w.activeTab]))
                } else { actions.append(.focus(target)) }
            case .place:
                let rect = try location(w)
                for t in (checks.supportsTabs ? [target] : (tabs[w.id] ?? [target])) {
                    actions.append(.place(t, rect))
                }
            case .start, .chooseTab:
                guard w.kind == .terminal, let targets = tabs[w.id], targets.indices.contains(w.activeTab) else { throw invalidTab }
                let t = targets[w.activeTab], index = checks.supportsTabs ? w.activeTab : 0
                if step.kind == .chooseTab { actions.append(.selectTab(t, index)); continue }
                guard shells[t]?.contains(index) == true, w.panes.allSatisfy({ $0.tab == w.activeTab }) else {
                    throw WorkspaceProblem("A launch must follow a newly opened, idle shell. Check \(t.label), tab \(index + 1).")
                }
                let launch = try terminalPlan(w, index: w.activeTab, target: t, tab: index)
                actions.append(.launch(t, index, launch))
            case .appendTab:
                guard w.kind == .terminal && w.panes.allSatisfy({ $0.tab == w.activeTab }) else { throw invalidTab }
                try openTab(w, index: w.activeTab, original: target)
            case .folder:
                guard w.kind == .finder else { throw invalid }
                try validateFolder(w.page)
                actions.append(.folder(target, w.page))
            case .pages:
                guard let previous = pages[target] else { throw webError }
                try validatePages(w)
                if w.tabs.starts(with: previous.tabs) {
                    let prior = previous.tabs.count
                    actions.append(.tabs(target, prior, Array(w.tabs.dropFirst(prior)), w.activeTab))
                } else if let change = WorkspaceNavigation(before: previous, after: w) {
                    actions.append(.navigate(target, change))
                } else {
                    throw WorkspaceProblem("The browser tabs no longer match. Change one selected tab at a time or make the step manual.")
                }
                pages[target] = w
            default: throw invalid
            }
        }
        guard actions.count <= 600 else { throw WorkspaceProblem("Split this plan into smaller workflows.") }
        return Self(tool: tool, name: workflow.name, displays: displays, actions: actions, notices: notices)
    }
}

extension WorkspaceWindow {
    var scriptBundle: String? {
        switch kind {
        case .terminal: return WorkspaceScripts.terminal
        case .finder: return WorkspaceScripts.finder
        case .document: return DesktopInspection.supported.contains(bundle) ? bundle : nil
        case .safari: return WorkspaceScripts.safari
        case .chrome: return WorkspaceScripts.chrome
        default: return nil
        }
    }
}
