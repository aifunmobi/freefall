import AppKit
import SwiftUI
import Testing
@testable import FreefallApp
@testable import FreefallClient
@testable import FreefallCore

@MainActor
struct DesktopControllerTests {
    private var display: WorkspaceDisplay { WorkflowRecordingTests.screen }

    private func fixture(_ test: (AppState, DesktopController) async throws -> Void) async throws {
        _ = NSApplication.shared
        let id = "org.freefall.tests.library.\(UUID())"
        let store = try #require(UserDefaults(suiteName: id))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer {
            store.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: dir)
        }
        let state = AppState(store: store, memory: MemoryStore(directory: dir))
        state.onboarded = true
        state.provider = "OpenAI"
        state.mode = .background
        state.captureMode = .screen
        state.readPermissions = { .init(screenRecording: true, accessibility: true, microphone: .denied) }
        state.recordReadiness = { _ in }
        state.keyIsSaved = { _ in false }
        state.ensureBrain = { _, _ in Issue.record("unexpected connection") }
        state.scheduleReconnect = { _, _ in Issue.record("unexpected reconnect") }
        var access = state.sessionAccess
        access.set(.workspaces, to: .session)
        access.set(.workflows, to: .session)
        state.applySessionAccess(access)
        let model = state.desktop
        model.checkInput = { true }
        model.checks.resolve = { "/opt/homebrew/bin/" + $0 }
        model.screens = { [display] in [display] }
        model.installTap = { _ in true }
        model.makeDriver = { ReplayDriver(send: { _ in Issue.record("unexpected Apple event"); return NSAppleEventDescriptor(string: "") }) }
        defer {
            state.endSession()
            for tool in DesktopTool.allCases { state.closeDesktop(tool) }
        }
        try await test(state, model)
    }

    private func eventually(_ check: () -> Bool) async throws {
        for _ in 0..<140 {
            if check() { return }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        try #require(check())
    }

    @Test func pauseAndResumeOneSessionOnlyWhenBothWindowsAreClosed() async throws {
        try await fixture { state, model in
            var config = SessionConfig()
            config.captureEnabled = false
            let client = ClientSession(config: config)
            state.session = client
            state.wire(client)
            state.status = .connected
            let app = AppDelegate(state: state)
            #expect(app.statusMenu().item(withTitle: "Workspaces…") != nil)
            #expect(app.statusMenu().item(withTitle: "Workflows…") != nil)
            #expect(client.accessValid)
            #expect(state.openDesktop(.workspaces))
            #expect(!client.accessValid && !client.mayTalk && client.stopped)
            #expect(!state.canStartLive)
            state.draft = "Keep this draft"
            state.ask(state.draft)
            state.startListening()
            state.setLive(true)
            #expect(!state.live && !state.listening && state.draft == "Keep this draft")
            #expect(client.connection.sentEvents == 0)
            #expect(state.openDesktop(.workflows))
            model.workspaceOptions.includeWeb = true
            model.workflowOptions.includeDocuments = true
            #expect(!model.workflowOptions.includeWeb && !model.workspaceOptions.includeDocuments)
            state.closeDesktop(.workspaces)
            #expect(model.workspaceOptions == .init() && model.workflowOptions.includeDocuments)
            #expect(!client.accessValid && !client.mayTalk)
            state.closeDesktop(.workflows)
            #expect(model.workflowOptions == .init())
            #expect(client.accessValid && client.stopped)
            #expect(state.session === client && state.sessionAccess.allows(.workspaces))
            #expect(model.contents.workspaces.isEmpty)
            state.endSession()
            #expect(!state.sessionAccess.allows(.workflows))
            client.resumeAfterLocalTools()
            #expect(!client.accessValid)
        }
    }

    @Test func editingAndSavingNeverStartsAnythingAndTheReviewIDIsSingleUse() async throws {
        try await fixture { state, model in
            #expect(state.openDesktop(.workflows))
            var sends = 0
            model.makeDriver = {
                ReplayDriver(send: { _ in
                    sends += 1
                    if sends > 3 { return NSAppleEventDescriptor(string: "\(sends - 3)") }
                    let reply = NSAppleEventDescriptor.list()
                    reply.insert(.init(string: "\(sends)"), at: 0)
                    reply.insert(.init(string: "/dev/ttys00\(sends)"), at: 0)
                    return reply
                }, pid: { _ in 234 }, installed: { _ in true }, geometry: { [display] in [display] }, checkFrame: false, executable: { _ in true }, delay: 0)
            }
            model.example()
            #expect(model.save(.workflows))
            #expect(sends == 0)
            model.prepare(.workflows)
            let first = try #require(model.review)
            model.dismissReview()
            model.approve(first.id)
            #expect(!model.busy && sends == 0)
            model.prepare(.workflows)
            let second = try #require(model.review)
            #expect(second.id != first.id)
            model.approve(first.id)
            #expect(!model.busy && sends == 0 && model.review?.id == second.id)
            model.approve(second.id)
            model.approve(second.id)
            try await eventually { !model.busy }
            #expect(model.issue.isEmpty && sends == 6)
            model.approve(second.id)
            #expect(sends == 6)
        }
    }

    @Test func noControlInGuideNoCaptureOnRevocationAndNoReviewAfterSessionEnds() async throws {
        try await fixture { state, model in
            #expect(state.openDesktop(.workflows))
            model.example()
            state.mode = .guide
            model.prepare(.workflows)
            let guide = try #require(model.review)
            #expect(model.runBlocker(guide) != nil)
            model.approve(guide.id)
            #expect(!model.busy && !model.issue.isEmpty)
            state.mode = .background
            model.prepare(.workflows)
            #expect(model.review != nil)
            state.endSession()
            #expect(model.review == nil)
            model.record()
            #expect(!model.busy && model.issue.contains("Session permissions"))
            #expect(state.openDesktop(.workspaces))
            model.capture()
            #expect(!model.busy && model.issue.contains("Session permissions"))
        }
    }

    @Test func stopDuringManualStepNeverContinuesTheRun() async throws {
        try await fixture { state, model in
            #expect(state.openDesktop(.workflows))
            model.example()
            model.workflow?.steps.insert(.init(kind: .checkpoint, message: "Check the setup"), at: 0)
            model.makeDriver = {
                ReplayDriver(send: { _ in
                    Issue.record("unexpected Apple event"); return NSAppleEventDescriptor(string: "")
                }, installed: { _ in true }, geometry: { [display] in [display] }, executable: { _ in true }, delay: 0)
            }
            model.prepare(.workflows)
            let plan = try #require(model.review)
            model.approve(plan.id)
            try await eventually { model.manual != nil }
            #expect(state.canStopTask)
            state.stop()
            model.resume()
            #expect(model.manual == nil && !model.busy && !state.canStopTask)
            try await Task.sleep(nanoseconds: 10_000_000)
            #expect(model.info.contains("Stopped"))
        }
    }

    @Test func separateObservationsRecordOnlyChangesAndCaptureTheWholeWorkspace() async throws {
        try await fixture { state, model in
            let start = ObservedDesktop(displays: [display], windows: [.init(key: "1", value: WorkflowRecordingTests.terminal(.shell))])
            var end = start
            end.windows.append(.init(key: "2", value: WorkflowRecordingTests.terminal(.codex)))
            let final = end
            model.observe = { _, isFinal, permission in
                try permission()
                return isFinal ? final : start
            }
            #expect(state.openDesktop(.workspaces))
            model.capture()
            try await eventually { !model.busy }
            #expect(model.workspace?.windows.count == 2 && model.workflow == nil)
            #expect(state.openDesktop(.workflows))
            model.record()
            try await eventually { model.activity == .recording }
            let menu = AppDelegate(state: state).statusMenu()
            #expect(menu.item(withTitle: "Finish recording") != nil)
            model.stopRecording()
            try await eventually { !model.busy }
            #expect(model.workflow?.steps.map(\.kind) == [.open])
            #expect(model.workflow?.steps.first?.window?.panes.first?.tool == .codex)
            #expect(model.workspace?.windows.count == 2)
            #expect(model.contents.workspaces.isEmpty && model.contents.workflows.isEmpty)
        }
    }
}

extension DesktopControllerTests {
    @Test func renderLibrariesAndApprovalAtNativeWindowSizes() async throws {
        try await fixture { state, model in
            #expect(state.openDesktop(.workspaces) && state.openDesktop(.workflows))
            var flow = RecordedWorkflow.example(display: display, folder: "/tmp")
            flow.steps[0].window?.panes[0].directory = "/Applications"
            flow.steps[1].window?.panes[0].directory = "/Users"
            model.workflow = flow
            try #require(model.save(.workflows))
            var snapshot = flow.arrangement
            snapshot.name = "Research desktop"
            snapshot.windows[0].panes[0].region = CGRect(x: 0, y: 0, width: 1, height: 0.58)
            snapshot.windows[0].panes[0].evidence = .pane
            snapshot.windows[0].panes.append(.init(region: CGRect(x: 0, y: 0.6, width: 1, height: 0.4),
                                                    tool: .shell, directory: "/tmp", evidence: .pane))
            snapshot.windows[0].layouts = [0: "70x50"]
            snapshot.windows[1].panes[0].evidence = .process
            snapshot.windows[2].panes[0].evidence = .vision
            model.workspace = snapshot
            try #require(model.save(.workspaces))
            model.clearMessage()
            for tool in DesktopTool.allCases {
                let w = AppWindows.make(tool.rawValue, state: state)
                #expect(w is FreefallWindow && w.styleMask.contains(.resizable))
                #expect(w.title == tool.label)
                #expect(w.contentMinSize.width <= 820 && w.contentMinSize.height <= 548)
                #expect(w.contentView?.bounds.width ?? 0 >= 816)
            }
            guard let folder = ProcessInfo.processInfo.environment["FREEFALL_TEST_ARTIFACTS"] else { return }
            for scheme in [ColorScheme.light, .dark] {
                @MainActor func shot(_ tool: DesktopTool, _ file: String, width: CGFloat = 960, height: CGFloat = 658) throws {
                    let view = DesktopLibraryView(state: state, model: model, tool: tool).environment(\.colorScheme, scheme)
                    let host = NSHostingView(rootView: view)
                    let rect = CGRect(x: -20_000, y: -20_000, width: width, height: height)
                    let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
                    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                    window.contentView = host
                    host.setFrameSize(rect.size)
                    host.layoutSubtreeIfNeeded()
                    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: rep)
                    let png = try #require(rep.representation(using: .png, properties: [:]))
                    let url = URL(fileURLWithPath: folder).appendingPathComponent("\(file)-\(scheme == .dark ? "dark" : "light").png")
                    try png.write(to: url)
                }
                try shot(.workspaces, "workspace")
                try shot(.workflows, "workflow")
                model.prepare(.workflows)
                try #require(model.review != nil)
                try shot(.workflows, "replay")
                model.dismissReview()
                var timed = flow
                timed.steps[1].recordedPause = 3.2
                timed.steps[2].recordedPause = 2
                timed.steps[3].recordedPause = 1.8
                timed.keepPauses = true
                model.workflow = timed
                try shot(.workflows, "workflow-timed", width: 816, height: 540)
                model.workflow = nil
                try shot(.workflows, "workflow-empty", width: 816, height: 540)
                model.workflow = model.contents.workflows.first
            }
        }
    }
}
