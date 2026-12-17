import AppKit
import FreefallClient
import FreefallCore

/// A recorded action identifies its original window by a library UUID. Only
/// the runner can bind that UUID to a new window in the current run.
struct WorkflowStep: Equatable, Identifiable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case open, place, focus, start, appendTab, chooseTab, folder, pages, button, pause, checkpoint

        var title: String {
            switch self {
            case .open: return "Open window"
            case .place: return "Move and resize"
            case .focus: return "Bring to front"
            case .start: return "Run in shell"
            case .appendTab: return "Open tab"
            case .chooseTab: return "Select tab"
            case .folder: return "Change folder"
            case .pages: return "Update tabs"
            case .button: return "Press button"
            case .pause: return "Wait"
            case .checkpoint: return "Manual step"
            }
        }

        var symbol: String {
            switch self {
            case .open: return "macwindow.badge.plus"
            case .place: return "rectangle.arrowtriangle.2.inward"
            case .focus: return "square.2.layers.3d.top.filled"
            case .start: return "terminal"
            case .appendTab: return "plus.rectangle.on.rectangle"
            case .chooseTab: return "rectangle.stack"
            case .folder: return "folder"
            case .pages: return "globe"
            case .button: return "cursorarrow.click"
            case .pause: return "clock"
            case .checkpoint: return "hand.raised"
            }
        }
    }
    var id = UUID()
    var kind: Kind
    var window: WorkspaceWindow?
    var button: WorkflowButton?
    var message = ""
    var seconds = 1.0
    /// Time between observed changes, never the time of day or raw input.
    var recordedPause: Double?

    var title: String {
        switch kind {
        case .open, .start, .appendTab, .pages: return window?.label ?? kind.title
        case .place, .focus: return window?.app ?? kind.title
        case .chooseTab: return "Tab \((window?.activeTab ?? 0) + 1)"
        case .folder: return window?.page ?? kind.title
        case .button: return button.map { "\($0.app) · \($0.name)" } ?? kind.title
        case .pause: return "\(seconds.formatted()) s"
        case .checkpoint: return message
        }
    }
}

struct RecordedWorkflow: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    var name: String
    var modified = Date()
    var displays: [WorkspaceDisplay]
    var steps: [WorkflowStep]
    var keepPauses: Bool?

    var hasPauses: Bool { steps.dropFirst().contains { $0.recordedPause != nil } }

    /// An editable example. It is never the result of capturing the screen.
    static func example(display: WorkspaceDisplay, folder: String) -> Self {
        let initial = CGRect(x: 0.05, y: 0.08, width: 0.65, height: 0.67)
        var steps = [WorkflowStep](), targets = [WorkspaceWindow]()
        for (index, tool) in [WorkspaceTool.codex, .claude, .gemini].enumerated() {
            let origin = initial.offsetBy(dx: 0.04 * Double(index), dy: 0.04 * Double(index))
            var terminal = WorkspaceWindow(app: "Terminal", bundle: WorkspaceScripts.terminal, kind: .terminal,
                                           display: display.id, region: origin,
                                           panes: [.init(tool: tool, directory: folder, evidence: .user, active: true)])
            steps.append(WorkflowStep(kind: .open, window: terminal))
            terminal.region = CGRect(x: Double(index) / 3, y: 0, width: 1.0 / 3, height: 1)
            targets.append(terminal)
        }
        for var window in targets {
            window.panes = []
            steps.append(WorkflowStep(kind: .place, window: window))
        }
        return Self(name: "Three coding terminals", displays: [display], steps: steps)
    }

    /// The layout at the last observed step, for visual review.
    var arrangement: WorkspaceSnapshot {
        var result = [WorkspaceWindow]()
        for step in steps {
            guard let w = step.window else { continue }
            if step.kind == .open { result.append(w); continue }
            guard let i = result.firstIndex(where: { $0.id == w.id }) else { continue }
            switch step.kind {
            case .place:
                result[i].display = w.display
                result[i].region = w.region
            case .start, .appendTab:
                result[i].panes.removeAll { $0.tab == w.activeTab }
                result[i].panes += w.panes
                result[i].layouts[w.activeTab] = w.layouts[w.activeTab]
                result[i].activeTab = w.activeTab
            case .chooseTab: result[i].activeTab = w.activeTab
            case .folder: result[i].page = w.page
            case .pages: result[i].tabs = w.tabs; result[i].activeTab = w.activeTab
            default: break
            }
        }
        return WorkspaceSnapshot(name: name, displays: displays, windows: result)
    }
}

/// Chronological state transitions between observations. Static background
/// windows never become part of the workflow. On the first change to an
/// existing window we first create a copy of its initial state. Every later
/// step can address only that copy, never the user's actual window.
struct WorkflowRecording {
    static let limit = 250
    private(set) var workflow: RecordedWorkflow
    private var previous: [String: WorkspaceWindow] = [:]
    private var bindings: [String: UUID] = [:]
    private var front: String?
    private var knownUnsupported: Set<String> = []
    /// Once a tab identity is uncertain, even a later append cannot safely
    /// assume the prior URLs or number of tabs in this copied window.
    private var manualPages: Set<UUID> = []
    private var missing: Set<String> = []
    private var lastMotionTime = -Double.infinity
    private var lastManualTime = -Double.infinity
    private var lastStepTime: Double?
    var full: Bool { workflow.steps.count >= Self.limit }

    init(name: String, baseline: ObservedDesktop) {
        workflow = .init(name: name, displays: baseline.displays, steps: [])
        front = baseline.front
        for source in baseline.windows {
            if source.value.selected { previous[source.key] = source.value }
            else { knownUnsupported.insert(source.key) }
        }
    }

    mutating func append(_ step: WorkflowStep, at time: Double) {
        guard !full else { return }
        var observed = step
        // Ignore sub-second polling jitter and time before the first change.
        // Steps detected in the same poll do not manufacture extra waits.
        if let previous = lastStepTime, time.isFinite, time - previous >= 1 {
            observed.recordedPause = min(600, ((time - previous) * 10).rounded() / 10)
        }
        if time.isFinite { lastStepTime = time }
        workflow.steps.append(observed)
    }

    mutating func checkpoint(_ text: String, at time: Double) {
        if workflow.steps.last?.message == text && time - lastManualTime < 1.5 { return }
        append(.init(kind: .checkpoint, message: text), at: time)
        lastManualTime = time
    }

    mutating func observe(_ desktop: ObservedDesktop, at time: Double) {
        for display in desktop.displays where !workflow.displays.contains(where: { $0.id == display.id }) {
            workflow.displays.append(display)
        }
        let visible = Set(desktop.windows.map(\.key))
        if let key = desktop.front {
            if key != front, let id = bindings[key], var ref = previous[key],
               ref.kind != .document, ref.kind != .unsupported {
                ref.id = id
                ref.panes = []
                ref.page = ""
                ref.tabs = []
                ref.layouts = [:]
                append(.init(kind: .focus, window: ref), at: time)
            }
            front = key
        }
        // One transient miss (a Space animation or an app resize) is common.
        // Retire the binding after two, never record a close against a live app.
        for key in Set(previous.keys).subtracting(visible) {
            if missing.contains(key) {
                if let w = previous[key], bindings.removeValue(forKey: key) != nil {
                    checkpoint("The \(w.app) window left the screen. Close or minimize its copy if needed.", at: time)
                }
                previous[key] = nil
            } else { missing.insert(key) }
        }
        missing.subtract(visible)
        for observation in desktop.windows {
            guard !full else { return }
            let key = observation.key
            var current = observation.value
            guard current.selected, current.kind != .unsupported else {
                if knownUnsupported.insert(key).inserted && previous[key] == nil {
                    checkpoint("Open \(current.app) as demonstrated. \(current.note)", at: time)
                }
                continue
            }
            if let id = bindings[key] { current.id = id }
            guard var before = previous[key], before.bundle == current.bundle else {
                bindings[key] = current.id
                append(.init(kind: .open, window: current), at: time)
                previous[key] = current
                continue
            }
            before.id = current.id
            // Do not lose a Vision match during a fast pass without OCR.
            for i in current.panes.indices where current.panes[i].tool == .unknown && i < before.panes.count {
                let prior = before.panes[i]
                if prior.evidence == .vision, prior.tab == current.panes[i].tab, prior.directory == current.panes[i].directory {
                    current.panes[i].tool = prior.tool
                    current.panes[i].evidence = .vision
                }
            }
            // The final scan can identify an untouched window using OCR.
            // Recognition alone isn't an observed action.
            if bindings[key] == nil && before.panes.count == current.panes.count {
                for i in before.panes.indices where before.panes[i].tool == .unknown && current.panes[i].evidence == .vision {
                    before.panes[i].tool = current.panes[i].tool
                    before.panes[i].evidence = .vision
                }
            }
            let moved = before.display != current.display || before.region != current.region
            let changed = !current.sameContents(as: before)
            guard moved || changed else { previous[key] = current; continue }
            if bindings[key] == nil {
                bindings[key] = current.id
                append(.init(kind: .open, window: before), at: time)
            }
            if changed { contentChanged(from: before, to: current, at: time) }
            if moved {
                var placement = current
                placement.panes = []
                placement.page = ""
                placement.tabs = []
                placement.layouts = [:]
                var step = WorkflowStep(kind: .place, window: placement)
                if let last = workflow.steps.last, last.kind == .place, last.window?.id == current.id,
                   time - lastMotionTime < 1.2 {
                    step.id = last.id
                    step.recordedPause = last.recordedPause
                    workflow.steps[workflow.steps.count - 1] = step
                    lastStepTime = time
                } else { append(step, at: time) }
                lastMotionTime = time
            }
            previous[key] = current
        }
    }

    private mutating func contentChanged(from before: WorkspaceWindow, to after: WorkspaceWindow, at time: Double) {
        switch after.kind {
        case .terminal:
            var changedTab: Int?
            for tab in Set(after.panes.map(\.tab)).sorted() {
                var action = after
                action.panes = after.panes.filter { $0.tab == tab }
                action.layouts = after.layouts.filter { $0.key == tab }
                action.activeTab = tab
                let old = before.panes.filter { $0.tab == tab }
                if old.isEmpty {
                    append(.init(kind: .appendTab, window: action), at: time)
                } else if old.count == action.panes.count && before.layouts[tab] == after.layouts[tab]
                            && zip(old, action.panes).allSatisfy({ $0.directory == $1.directory && $0.tool == $1.tool
                                && $0.region == $1.region && $0.active == $1.active }) {
                    continue
                } else if before.layouts[tab] != nil, after.layouts[tab] != nil, updateSplitSetup(action) {
                    // Never type into a running tmux pane. Construct the final
                    // visible pane tree in one reviewed, isolated launch.
                } else if old.count == 1, old[0].tool == .shell, before.layouts[tab] == nil {
                    append(.init(kind: .start, window: action), at: time)
                } else if old.count == 1, old[0].tool == .unknown, action.panes.count == 1, action.panes[0].tool != .unknown,
                          replaceUnknown(in: action) {
                    // A program which started before its identity was known.
                } else {
                    checkpoint("Check Terminal tab \(tab + 1) · \(action.label). Its running process or splits changed.", at: time)
                    continue
                }
                changedTab = tab
            }
            if before.terminalTabCount > after.terminalTabCount {
                checkpoint("A Terminal tab was closed. Check the copied window.", at: time)
            } else if after.activeTab != before.activeTab && changedTab != after.activeTab {
                var reference = after
                reference.panes = []
                reference.layouts = [:]
                append(.init(kind: .chooseTab, window: reference), at: time)
            }
        case .finder: append(.init(kind: .folder, window: after), at: time)
        case .document: checkpoint("The document in \(after.app) changed. Check the saved file before continuing.", at: time)
        case .safari, .chrome:
            if !manualPages.contains(after.id),
               after.tabs.starts(with: before.tabs) || WorkspaceNavigation(before: before, after: after) != nil {
                append(.init(kind: .pages, window: after), at: time)
            } else {
                manualPages.insert(after.id)
                checkpoint("Check the tabs in the \(after.app) copy. Make this change manually before continuing.", at: time)
            }
        default: break
        }
    }

    private mutating func updateSplitSetup(_ action: WorkspaceWindow) -> Bool {
        let tab = action.activeTab
        for index in workflow.steps.indices.reversed() where workflow.steps[index].window?.id == action.id {
            guard var w = workflow.steps[index].window, w.layouts[tab] != nil,
                  [.open, .appendTab, .start].contains(workflow.steps[index].kind) else { continue }
            // Do not silently erase a previously detected program that exited.
            var tools = action.panes.map(\.tool)
            for previous in w.panes where previous.tab == tab && ![.shell, .unknown].contains(previous.tool) {
                guard let match = tools.firstIndex(of: previous.tool) else { return false }
                tools.remove(at: match)
            }
            w.panes.removeAll { $0.tab == tab }
            w.panes.append(contentsOf: action.panes)
            w.panes.sort { $0.tab < $1.tab }
            w.layouts[tab] = action.layouts[tab]
            w.note = "Changes inside tmux are combined into one launch with the final pane layout."
            workflow.steps[index].window = w
            return true
        }
        return false
    }

    private mutating func replaceUnknown(in action: WorkspaceWindow) -> Bool {
        for index in workflow.steps.indices.reversed() where workflow.steps[index].window?.id == action.id {
            guard let pane = workflow.steps[index].window?.panes.firstIndex(where: { $0.tab == action.activeTab }) else { continue }
            guard workflow.steps[index].window?.panes[pane].tool == .unknown else { return false }
            workflow.steps[index].window?.panes[pane] = action.panes[0]
            return true
        }
        return false
    }
}
