import AppKit
import Combine
import FreefallClient
import FreefallCore

/// Main-thread coordinator for the two local tools. The editor, approvals
/// and run bindings live in memory. Only an explicit Save writes a record.
final class DesktopController: ObservableObject {
    enum Activity: Equatable {
        case capturing, baseline, recording, finishing, running(DesktopTool, Int, Int)
        var tool: DesktopTool {
            switch self {
            case .capturing: return .workspaces
            case .running(let tool, _, _): return tool
            default: return .workflows
            }
        }
        var label: String {
            switch self {
            case .capturing: return "Reading workspace"
            case .baseline: return "Preparing recording"
            case .recording: return "Recording workflow"
            case .finishing: return "Checking last steps"
            case .running(_, let n, let total): return "Step \(n + 1) of \(total)"
            }
        }
    }
    private weak var state: AppState?
    private let library: DesktopLibrary
    private var loaded = false
    @Published private(set) var contents = DesktopLibrary.Contents()
    @Published var workspace: WorkspaceSnapshot?
    @Published var workflow: RecordedWorkflow?
    struct Options: Equatable {
        var includeWeb = false
        var includeDocuments = false
    }
    @Published var workspaceOptions = Options()
    @Published var workflowOptions = Options()
    @Published var buttonApp = ""
    @Published var info = ""
    @Published var issue = ""
    @Published private(set) var activity: Activity? {
        didSet { state?.desktopActivity = activity?.label }
    }
    @Published private(set) var review: DesktopReplay?
    @Published private(set) var manual: String?
    @Published private(set) var count = 0
    @Published private(set) var lastStep = ""
    var busy: Bool { activity != nil }
    private var task: Task<Void, Never>?
    private var token = UUID()
    private var recorder: WorkflowRecording?
    private var tap: UserInputTap?
    private var clicks: Any?
    private var finishRequested = false
    private var continueStep: CheckedContinuation<Void, Error>?
    private var reviewedScope: WorkspaceScope?
    var makeDriver: @MainActor () -> ReplayDriver = { ReplayDriver() }
    var screens = WorkspaceDisplay.current
    var checks = DesktopReplay.Checks()
    var checkInput = { CGPreflightListenEventAccess() }
    var installTap: (UserInputTap) -> Bool = { $0.start() }
    typealias Observe = (WorkspaceScope, Bool, @escaping @MainActor () throws -> Void) async throws -> ObservedDesktop
    var observe: Observe = WorkspaceScanner.observe

    init(state: AppState, library: DesktopLibrary) {
        self.state = state
        self.library = library
    }

    func load(force: Bool = false) {
        guard force || !loaded else { return }
        do {
            contents = try library.load()
            loaded = true
            issue = ""
        } catch { issue = error.localizedDescription }
    }

    func clearMessage() {
        issue = ""
        info = ""
    }

    func closed(_ tool: DesktopTool) {
        if activity?.tool == tool { cancel() }
        if review?.tool == tool { dismissReview() }
        // Drafts stay in memory across window closes. Observation options
        // with a wider scope always require an explicit choice next time.
        if tool == .workspaces { workspaceOptions = Options() }
        else { workflowOptions = Options(); buttonApp = "" }
    }

    func saved(_ tool: DesktopTool) -> Bool {
        if tool == .workspaces, let item = workspace { return contents.workspaces.contains { $0.id == item.id } }
        if tool == .workflows, let item = workflow { return contents.workflows.contains { $0.id == item.id } }
        return false
    }

    func changed(_ tool: DesktopTool) -> Bool {
        if tool == .workspaces, let item = workspace { return !contents.workspaces.contains(item) }
        if tool == .workflows, let item = workflow { return !contents.workflows.contains(item) }
        return false
    }

    @discardableResult func save(_ tool: DesktopTool) -> Bool {
        guard !busy else { return false }
        clearMessage()
        do {
            var next = contents
            if tool == .workspaces, let item = workspace { try next.add(item) }
            else if tool == .workflows, let item = workflow { try next.add(item) }
            else { return false }
            contents = try library.save(next)
            if tool == .workspaces { workspace = contents.workspaces.first }
            else { workflow = contents.workflows.first }
            info = "Saved on this Mac."
            return true
        } catch { issue = error.localizedDescription; return false }
    }

    func remove(_ tool: DesktopTool) {
        guard !busy else { return }
        clearMessage()
        do {
            var next = contents
            if tool == .workspaces { next.workspaces.removeAll { $0.id == workspace?.id } }
            else { next.workflows.removeAll { $0.id == workflow?.id } }
            contents = try library.save(next)
            if tool == .workspaces { workspace = nil } else { workflow = nil }
            info = "Removed from the local library."
        } catch { issue = error.localizedDescription }
    }

    func example() {
        guard !busy, let display = screens().first else { return }
        clearMessage()
        workflow = .example(display: display, folder: FileManager.default.homeDirectoryForCurrentUser.path)
        info = "Editable example. Change the folders, tools or positions before replaying."
    }

    func systemSettingsLink(_ tool: DesktopTool) -> String? {
        guard let state, state.sessionAccess.allows(tool.capability), state.accessProblem() == nil else { return nil }
        if !state.currentPermissions().accessibility { return "Privacy_Accessibility" }
        if tool == .workflows, state.sessionAccess.allows(.inputMonitoring), !checkInput() { return "Privacy_ListenEvent" }
        return nil
    }

    func blocker(_ tool: DesktopTool, acting: Bool = false) -> String? {
        guard let state, state.desktopWindows.contains(tool), !state.firstLook, state.status != .connecting else {
            return "Wait for the session to finish starting."
        }
        guard state.sessionAccess.allows(tool.capability) else {
            return "Turn on \(tool.capability.label) in Session permissions."
        }
        if let reason = state.accessProblem() { return reason.full }
        guard state.currentPermissions().accessibility else {
            return "Allow Accessibility for Freefall in System Settings → Privacy & Security."
        }
        if acting || tool == .workflows {
            guard state.sessionAccess.allows(.inputMonitoring) else { return "Enable Input Monitoring in Session permissions for the emergency stop." }
            guard checkInput() else { return "Allow Input Monitoring in System Settings → Privacy & Security, then reopen Freefall." }
        }
        if acting {
            guard state.sessionAccess.allows(.control) else { return "Enable Computer control in Session permissions before running." }
            guard state.effectiveMode == .background || state.effectiveMode == .drive else {
                return "Preview only in \(state.effectiveMode.title). Choose Background or Drive with a non-Demo model to run."
            }
        }
        return nil
    }

    private func scope(for tool: DesktopTool, recording: Bool = false) throws -> WorkspaceScope {
        guard let state else { throw CancellationError() }
        func target(_ name: String?) throws -> WorkspaceScope.Target {
            guard let name, let app = Apps.find(name), app.processIdentifier != getpid(), let bundle = app.bundleIdentifier,
                  app.activationPolicy == .regular,
                  NSRunningApplication.runningApplications(withBundleIdentifier: bundle).count == 1 else {
                throw WorkspaceProblem("Choose a single running app and keep it open.")
            }
            return .init(bundle: bundle, pid: app.processIdentifier)
        }
        let bound = try state.captureMode == .app ? target(state.sharedApp) : nil
        let button = try recording && !buttonApp.isEmpty ? target(buttonApp) : nil
        if let button, !WorkflowButton.allowedApp(button.bundle) || (bound != nil && button != bound) {
            throw WorkspaceProblem("Choose an eligible button app within the current sharing scope.")
        }
        let options = tool == .workspaces ? workspaceOptions : workflowOptions
        return .init(target: bound, includeWeb: options.includeWeb, includeDocuments: options.includeDocuments, clickTarget: button)
    }

    private func validate(_ tool: DesktopTool, scope: WorkspaceScope, id: UUID, plan: DesktopReplay? = nil) throws {
        guard id == token, !Task.isCancelled else { throw CancellationError() }
        if let message = blocker(tool, acting: plan != nil) { throw WorkspaceProblem(message) }
        guard scope == (try self.scope(for: tool, recording: tool == .workflows && plan == nil)) else {
            throw WorkspaceProblem("The selected app or capture options changed. Review the scope again.")
        }
        if let plan, !plan.missing.isEmpty {
            throw WorkspaceProblem("Couldn’t locate \(plan.missing.joined(separator: ", ")). Choose Other program and enter its full path.")
        }
        if scope.target != nil, plan?.actions.contains(where: { $0.bundle.map(DesktopInspection.supported.contains) == true }) == true {
            throw WorkspaceProblem("Opening documents needs a separate app instance. Deselect documents in Private mode.")
        }
        if let target = scope.target, let plan, plan.actions.compactMap(\.bundle).contains(where: { $0 != target.bundle }) {
            throw WorkspaceProblem("Private mode limits this run to the selected app. Remove other apps or change the sharing scope.")
        }
    }

    private func finish(_ id: UUID) {
        guard token == id else { return }
        token = UUID()
        task = nil
        recorder = nil
        finishRequested = false
        if let clicks { NSEvent.removeMonitor(clicks); self.clicks = nil }
        tap?.stop()
        tap = nil
        continueStep?.resume(throwing: CancellationError())
        continueStep = nil
        manual = nil
        activity = nil
        SecureFieldMask.restoreManualAccessibility()
    }

    func cancel() {
        dismissReview()
        guard let activity else { return }
        task?.cancel()
        if case .running = activity {
            info = "Stopped. Completed steps and any windows already opened are still in place."
        } else { info = "Cancelled. No new recording was saved." }
        finish(token)
    }

    private func watch(_ id: UUID, scope: WorkspaceScope, recording: Bool) throws {
        let tap = UserInputTap(clock: SessionClock())
        tap.tolerance = state?.pointerTolerance.effective(for: state?.effectiveMode ?? .background) ?? .standard
        tap.agentBusy = { [weak self] in
            guard let self, self.token == id, case .running = self.activity else { return false }
            return self.manual == nil
        }
        tap.onDecision = { [weak self] decision, _ in
            guard decision == .killAll || decision == .interrupt else { return }
            DispatchQueue.main.async { if self?.token == id { self?.cancel() } }
        }
        guard installTap(tap) else { throw WorkspaceProblem("Freefall could not enable the emergency stop. Check Input Monitoring.") }
        self.tap = tap
        if recording, let target = scope.clickTarget {
            clicks = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, self.token == id, self.activity == .recording, let cg = event.cgEvent,
                      !InjectedInput.isOurs(cg), (try? self.validate(.workflows, scope: scope, id: id)) != nil,
                      Apps.pidAt(cg.location) == target.pid else { return }
                if let button = WorkflowButton.inspect(at: cg.location, target: target) {
                    self.recorder?.append(.init(kind: .button, button: button), at: ProcessInfo.processInfo.systemUptime)
                } else {
                    self.recorder?.checkpoint("Complete the unrecognized interaction in \(self.buttonApp). No text or coordinates were saved.",
                                              at: ProcessInfo.processInfo.systemUptime)
                }
                self.updateCount()
            }
            guard clicks != nil else { throw WorkspaceProblem("Freefall couldn’t observe button clicks. Check Input Monitoring.") }
        }
    }

    func capture() {
        guard !busy else { return }
        dismissReview()
        clearMessage()
        let id = token
        do {
            let scope = try scope(for: .workspaces)
            try validate(.workspaces, scope: scope, id: id)
            activity = .capturing
            task = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.finish(id) }
                do {
                    let desktop = try await self.observe(scope, true) { try self.validate(.workspaces, scope: scope, id: id) }
                    try self.validate(.workspaces, scope: scope, id: id)
                    guard !desktop.windows.isEmpty else { throw WorkspaceProblem("No matching windows are visible in this Space.") }
                    let captured = desktop.snapshot(name: "Workspace \(Date().formatted(date: .abbreviated, time: .shortened))")
                    self.workspace = captured
                    let omitted = captured.windows.count - captured.selected.count
                    self.info = "Found \(captured.windows.count) windows. \(omitted) excluded. Review folders and programs before duplicating."
                } catch { if self.token == id { self.issue = error.localizedDescription } }
            }
        } catch { issue = error.localizedDescription; finish(id) }
    }

    private func updateCount() {
        count = recorder?.workflow.steps.count ?? 0
        if let last = recorder?.workflow.steps.last { lastStep = last.kind.title + " · " + last.title }
    }

    func record() {
        guard !busy else { return }
        dismissReview()
        clearMessage()
        count = 0
        lastStep = ""
        let id = token
        do {
            let scope = try scope(for: .workflows, recording: true)
            try validate(.workflows, scope: scope, id: id)
            try watch(id, scope: scope, recording: true)
            activity = .baseline
            task = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.finish(id) }
                do {
                    let permission: @MainActor () throws -> Void = { try self.validate(.workflows, scope: scope, id: id) }
                    let baseline = try await self.observe(scope, false, permission)
                    try permission()
                    let name = "Workflow \(Date().formatted(date: .abbreviated, time: .shortened))"
                    self.recorder = WorkflowRecording(name: name, baseline: baseline)
                    self.activity = .recording
                    while self.recorder?.full == false {
                        if !self.finishRequested { try await Task.sleep(nanoseconds: 360_000_000) }
                        try permission()
                        let final = self.finishRequested
                        let desktop = try await self.observe(scope, final, permission)
                        try permission()
                        self.recorder?.observe(desktop, at: ProcessInfo.processInfo.systemUptime)
                        self.updateCount()
                        if final { break }
                    }
                    guard let recorder = self.recorder, !recorder.workflow.steps.isEmpty else {
                        throw WorkspaceProblem("No changes detected. Start recording before you open, launch or move windows.")
                    }
                    self.workflow = recorder.workflow
                    self.info = recorder.full ? "Reached \(WorkflowRecording.limit) steps. Review this recording before continuing." :
                        "Recorded \(self.count) steps. Check the order and fill in any manual steps."
                } catch { if self.token == id { self.issue = error.localizedDescription } }
            }
        } catch { issue = error.localizedDescription; finish(id) }
    }

    func stopRecording() {
        guard activity == .recording else { return }
        finishRequested = true
        activity = .finishing
    }

    func dismissReview() {
        review = nil
        reviewedScope = nil
    }

    func prepare(_ tool: DesktopTool) {
        guard !busy else { return }
        clearMessage()
        dismissReview()
        do {
            let plan: DesktopReplay
            if tool == .workspaces, let workspace { plan = try .prepare(workspace, on: screens(), checks: checks) }
            else if tool == .workflows, let workflow { plan = try .prepare(workflow, on: screens(), checks: checks) }
            else { return }
            reviewedScope = try scope(for: tool)
            review = plan
        } catch { issue = error.localizedDescription }
    }

    func runBlocker(_ plan: DesktopReplay) -> String? {
        guard let scope = reviewedScope, review?.id == plan.id else { return "Review again before running." }
        do { try validate(plan.tool, scope: scope, id: token, plan: plan); return nil }
        catch { return error.localizedDescription }
    }

    /// Only the explicit Run button receives a fresh review id. Consume it
    /// before dispatch so a double click, retry or sheet redraw can't run twice.
    func approve(_ reviewID: UUID) {
        guard !busy, let plan = review, plan.id == reviewID, let scope = reviewedScope else { return }
        dismissReview()
        let id = token
        do {
            try validate(plan.tool, scope: scope, id: id, plan: plan)
            try watch(id, scope: scope, recording: false)
            activity = .running(plan.tool, 0, plan.actions.count)
            task = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.finish(id) }
                var step = 0
                do {
                    let driver = self.makeDriver()
                    try await driver.run(plan, validate: {
                        try self.validate(plan.tool, scope: scope, id: id, plan: plan)
                    }, progress: { index in
                        step = index + 1
                        self.activity = .running(plan.tool, index, plan.actions.count)
                    }, checkpoint: { instruction in
                        self.manual = instruction
                        self.state?.showDesktopTool(plan.tool)
                        try await withCheckedThrowingContinuation { self.continueStep = $0 }
                    })
                    guard id == self.token else { return }
                    let changes = driver.adjusted.isEmpty ? "" : " macOS adjusted the size or position of " + driver.adjusted.sorted().joined(separator: ", ") + "."
                    self.info = "Completed \(plan.actions.count) steps." + changes
                } catch {
                    guard id == self.token else { return }
                    self.issue = step == 0 ? error.localizedDescription :
                        "Stopped at step \(step). \(error.localizedDescription) Earlier steps are still in place."
                }
            }
        } catch { issue = error.localizedDescription; finish(id) }
    }

    func resume() {
        manual = nil
        let continuation = continueStep
        continueStep = nil
        continuation?.resume()
    }
}
