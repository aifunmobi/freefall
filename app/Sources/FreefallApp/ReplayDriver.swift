import AppKit
import FreefallClient
import FreefallCore

/// Dispatches only to windows created and identified in this instance. The
/// map is discarded on completion, cancellation or the first failed step.
@MainActor
final class ReplayDriver {
    struct Window {
        let id: Int
        let pid: pid_t
        var ttys: [String]
    }

    typealias Script = (String) throws -> NSAppleEventDescriptor
    typealias Lookup = (String) -> pid_t?
    private var windows: [ReplayTarget: Window] = [:]
    private var documents: [ReplayTarget: (NSRunningApplication, AXNode, String)] = [:]
    private var buttonOwners: [String: pid_t] = [:]
    private var used = false
    private let send: Script
    private let pid: Lookup
    private let installed: (String) -> Bool
    private let geometry: () -> [WorkspaceDisplay]
    private let checkFrame: Bool
    private let executable: (String) -> Bool
    private let delay: UInt64
    private(set) var adjusted = Set<String>()

    init(send: @escaping Script = WorkspaceScripts.run, pid: @escaping Lookup = { bundle in
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
        return apps.count == 1 ? apps[0].processIdentifier : nil
    }, installed: @escaping (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil },
         geometry: @escaping () -> [WorkspaceDisplay] = WorkspaceDisplay.current, checkFrame: Bool = true,
         executable: @escaping (String) -> Bool = { FreefallCore.ChatGPTPlan.trustedExecutable($0) },
         delay: UInt64 = 330_000_000) {
        self.send = send
        self.pid = pid
        self.installed = installed
        self.geometry = geometry
        self.checkFrame = checkFrame
        self.executable = executable
        self.delay = delay
    }

    private var windowMissing: WorkspaceProblem {
        WorkspaceProblem("A window or tab could not be identified. No existing window will be used in its place.")
    }

    private func lookup(_ target: ReplayTarget) throws -> Window {
        guard let w = windows[target], pid(target.bundle) == w.pid else { throw windowMissing }
        return w
    }

    private func record(_ target: ReplayTarget, id: String?, tty: String? = nil) throws {
        guard let value = id.flatMap(Int.init), value > 0, let owner = pid(target.bundle), owner > 0,
              windows[target] == nil, !windows.values.contains(where: { $0.id == value && $0.pid == owner })
        else { throw windowMissing }
        if target.bundle == WorkspaceScripts.terminal {
            guard let tty, validTTY(tty) else { throw windowMissing }
        }
        windows[target] = Window(id: value, pid: owner, ttys: tty.map { [$0] } ?? [])
    }

    private func validTTY(_ raw: String) -> Bool {
        raw.range(of: #"^/dev/tty[a-zA-Z0-9]{1,16}$"#, options: .regularExpression) != nil
            && !windows.values.contains(where: { $0.ttys.contains(raw) })
    }

    private func verify(_ target: ReplayTarget, _ frame: CGRect) throws {
        guard checkFrame else { return }
        let w = try lookup(target)
        let source = try WorkspaceScripts.script(target.bundle, "return (bounds of window id \(w.id) as list)")
        let values = try send(source).values.map { CGFloat($0.int32Value) }
        guard values.count == 4 else { throw windowMissing }
        // Terminal sizes are rounded to character cells. Report any difference
        // instead of claiming the platform reproduced it pixel for pixel.
        if values != [frame.minX, frame.minY, frame.maxX, frame.maxY] { adjusted.insert(target.label) }
        else { adjusted.remove(target.label) }
    }

    private func expect(_ reply: NSAppleEventDescriptor, _ w: Window) throws {
        guard reply.stringValue.flatMap(Int.init) == w.id else { throw windowMissing }
    }

    /// The user may leave a review open or pause at a checkpoint. Validate
    /// the actual launch inputs again, including inactive tmux panes.
    private func checkInputs(_ action: ReplayAction) throws {
        for path in action.folders where !WorkspaceSafety.folderExists(path) {
            throw WorkspaceProblem("A reviewed folder is no longer available. Check \(path) before running.")
        }
        if case .document(let target, _, let path) = action, !DesktopInspection.eligible(path, in: target.bundle) {
            throw WorkspaceProblem("A saved document is unavailable or unsupported. Check \(path) before running.")
        }
        for program in action.programs where !executable(program) {
            throw WorkspaceProblem("Couldn’t verify \(program). Check the program’s location and permissions before starting.")
        }
    }

    private func preflight(_ plan: DesktopReplay) throws {
        guard geometry() == plan.displays else { throw WorkspaceProblem("Displays changed. Review the new positions before running.") }
        for action in plan.actions { try checkInputs(action) }
        for bundle in Set(plan.actions.compactMap(\.bundle)) {
            guard installed(bundle) else { throw WorkspaceProblem("Install \(bundle) or remove that step before running.") }
        }
        for case .button(let button) in plan.actions {
            guard let owner = pid(button.bundle), owner != getpid() else {
                throw WorkspaceProblem("Open a single instance of \(button.app) before replaying its button presses.")
            }
            buttonOwners[button.bundle] = owner
        }
    }

    /// Cancellation, expiry and target changes are checked between actions.
    /// A request already accepted by an app may finish after Stop. Never
    /// auto-retry a failed or ambiguous Apple Event.
    func run(_ plan: DesktopReplay,
             validate: () throws -> Void,
             progress: (Int) -> Void,
             checkpoint: (String) async throws -> Void) async throws {
        guard !used else { throw WorkspaceProblem("Review this plan again for another run.") }
        used = true
        try Task.checkCancellation()
        try validate()
        try preflight(plan)
        var previousWait = false
        for (index, action) in plan.actions.enumerated() {
            // Explicit waits already provide a gap between actions.
            if case .pause = action { previousWait = true }
            else {
                if index > 0 && delay > 0 && !previousWait { try await Task.sleep(nanoseconds: delay) }
                previousWait = false
            }
            try Task.checkCancellation()
            try validate()
            guard geometry() == plan.displays else { throw WorkspaceProblem("The screen layout changed during the run.") }
            progress(index)
            try checkInputs(action)
            switch action {
            case .terminal(let target, let rect, let launch):
                let reply = try send(WorkspaceScripts.openTerminal(command: launch.command, rect: rect))
                try record(target, id: reply.atIndex(1)?.stringValue, tty: reply.atIndex(2)?.stringValue)
                if let tty = windows[target]?.ttys.first { WorkspaceSockets.shared.remember(launch, tty: tty) }
                try verify(target, rect)
            case .appendTab(let target, let index, let launch):
                var w = try lookup(target)
                guard let first = w.ttys.first, index == w.ttys.count else { throw windowMissing }
                let response = try send(WorkspaceScripts.appendTab(window: w.id, tty: first, command: launch.command))
                guard let tab = response.stringValue, validTTY(tab) else { throw windowMissing }
                WorkspaceSockets.shared.remember(launch, tty: tab)
                w.ttys.append(tab)
                windows[target] = w
            case .selectTab(let target, let index):
                let w = try lookup(target)
                guard w.ttys.indices.contains(index) else { throw windowMissing }
                guard try send(WorkspaceScripts.chooseTab(window: w.id, tty: w.ttys[index])).booleanValue else { throw windowMissing }
            case .launch(let target, let index, let launch):
                let w = try lookup(target)
                guard w.ttys.indices.contains(index) else { throw windowMissing }
                let script = try WorkspaceScripts.launchInNewShell(window: w.id, tty: w.ttys[index], command: launch.command)
                guard try send(script).booleanValue else { throw windowMissing }
                WorkspaceSockets.shared.remember(launch, tty: w.ttys[index])
            case .document(let target, let rect, let path):
                let (app, node) = try await DesktopDocument.open(path, bundle: target.bundle, validate: validate)
                try Task.checkCancellation()
                try validate()
                documents[target] = (app, node, path)
                if try !DesktopDocument.arrange(node, app: app, path: path, frame: rect) { adjusted.insert(target.label) }
            case .focus(let target):
                let w = try lookup(target)
                try expect(send(WorkspaceScripts.focus(bundle: target.bundle, window: w.id, tty: w.ttys.first)), w)
            case .place(let target, let rect):
                if let (app, node, path) = documents[target] {
                    if try DesktopDocument.arrange(node, app: app, path: path, frame: rect) { adjusted.remove(target.label) }
                    else { adjusted.insert(target.label) }
                    continue
                }
                let w = try lookup(target)
                let script = try WorkspaceScripts.move(bundle: target.bundle, window: w.id, rect: rect, tty: w.ttys.first)
                try expect(send(script), w)
                try verify(target, rect)
            case .finder(let target, let rect, let folder):
                try record(target, id: send(WorkspaceScripts.openFolder(path: folder, rect: rect)).stringValue)
                try verify(target, rect)
            case .folder(let target, let path):
                let w = try lookup(target)
                try expect(send(WorkspaceScripts.changeFolder(window: w.id, path: path)), w)
            case .browser(let target, let rect, let urls, let selected):
                let script = try WorkspaceScripts.openPages(bundle: target.bundle, urls: urls, selected: selected, rect: rect)
                try record(target, id: send(script).stringValue)
                try verify(target, rect)
            case .navigate(let target, let change):
                let w = try lookup(target)
                let script = try WorkspaceScripts.navigate(bundle: target.bundle, window: w.id, change: change)
                try expect(send(script), w)
            case .tabs(let target, let prior, let urls, let selected):
                let w = try lookup(target)
                let script = try WorkspaceScripts.updatePages(bundle: target.bundle, window: w.id, prior: prior, urls: urls, selected: selected)
                try expect(send(script), w)
            case .pause(let seconds):
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            case .checkpoint(let text):
                try await checkpoint(text)
            case .button(let button):
                guard let owner = buttonOwners[button.bundle], pid(button.bundle) == owner else { throw windowMissing }
                let node = try await Task.detached(priority: .userInitiated) { try button.resolve(pid: owner) }.value
                try Task.checkCancellation()
                try validate()
                guard pid(button.bundle) == owner, SecureFieldMask.shared.verdict(.app(owner)) == .mask([]),
                      node.pid == owner, node.role == kAXButtonRole, node.identifier == button.identifier,
                      (node.title.isEmpty ? node.label : node.title) == button.name, node.enabled,
                      WorkflowButton.validHierarchy(node), node.perform(kAXPressAction) else {
                    throw WorkspaceProblem("The app couldn’t press “\(button.name)”. Check the window before trying again.")
                }
            }
        }
    }
}
