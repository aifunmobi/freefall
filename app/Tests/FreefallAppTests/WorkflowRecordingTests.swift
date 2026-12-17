import Foundation
import Testing
@testable import FreefallApp

struct WorkflowRecordingTests {
    static let screen = WorkspaceDisplay(id: "1", name: "Display", visible: CGRect(x: 0, y: 25, width: 1800, height: 900))
    static func terminal(_ tool: WorkspaceTool, _ folder: String = "/tmp", x: Double = 0, width: Double = 0.5) -> WorkspaceWindow {
        WorkspaceWindow(app: "Terminal", bundle: WorkspaceScripts.terminal, kind: .terminal, display: screen.id,
                        region: CGRect(x: x, y: 0, width: width, height: 1),
                        panes: [.init(tool: tool, directory: folder, evidence: .process, active: true)])
    }

    private func observation(_ windows: [(String, WorkspaceWindow)]) -> ObservedDesktop {
        ObservedDesktop(displays: [Self.screen], windows: windows.map { .init(key: $0.0, value: $0.1) })
    }

    @Test func recordThreeAgentsThenTileLikeTheDemonstration() throws {
        let background = ("88/2", Self.terminal(.shell, "/tmp/background"))
        var recorder = WorkflowRecording(name: "Three terminals", baseline: observation([background]))
        var desktop = [background]
        let tools: [WorkspaceTool] = [.codex, .claude, .gemini]
        for (i, tool) in tools.enumerated() {
            let key = "12/\(i)"
            let seconds = Double(i * 4)
            desktop.append((key, Self.terminal(.shell)))
            recorder.observe(observation(desktop), at: seconds)
            desktop[i + 1].1 = Self.terminal(tool, "/tmp/Project \(i)")
            recorder.observe(observation(desktop), at: seconds + 1)
            recorder.observe(observation(desktop), at: seconds + 2)
        }
        for i in 0..<3 {
            desktop[i + 1].1.region = CGRect(x: Double(i) / 3, y: 0, width: 0.7, height: 0.95)
            recorder.observe(observation(desktop), at: 12 + Double(i))
            desktop[i + 1].1.region = CGRect(x: Double(i) / 3, y: 0, width: 1.0 / 3, height: 1)
            recorder.observe(observation(desktop), at: 12.5 + Double(i))
        }
        let workflow = recorder.workflow
        #expect(workflow.steps.map(\.kind) == [.open, .start, .open, .start, .open, .start, .place, .place, .place])
        let windows = workflow.arrangement.windows
        #expect(windows.map { $0.panes[0].tool } == tools)
        #expect(windows.map { $0.panes[0].directory } == ["/tmp/Project 0", "/tmp/Project 1", "/tmp/Project 2"])
        #expect(windows.map { Self.screen.frame(for: $0.region).minX } == [0, 600, 1200])
        #expect(Set(windows.map(\.id)).count == 3)
        #expect(!String(decoding: try JSONEncoder().encode(workflow), as: UTF8.self).contains("background"))
    }

    @Test func preexistingWindowsAreCopiedOnlyWhenUsed() throws {
        let before = observation([("a", Self.terminal(.shell)), ("b", Self.terminal(.codex))])
        var recorder = WorkflowRecording(name: "Change folders", baseline: before)
        for _ in 0..<8 { recorder.observe(before, at: 1) }
        #expect(recorder.workflow.steps.isEmpty)
        let after = observation([("a", Self.terminal(.shell, "/tmp/test")), ("b", Self.terminal(.codex))])
        recorder.observe(after, at: 2)
        #expect(recorder.workflow.steps.map(\.kind) == [.open, .start])
        let first = try #require(recorder.workflow.steps.first?.window)
        let next = try #require(recorder.workflow.steps.last?.window)
        #expect(first.id == next.id && next.panes.first?.directory == "/tmp/test")
        #expect(first.panes.first?.directory == "/tmp")
        recorder.observe(observation([]), at: 3)
        recorder.observe(after, at: 4)
        #expect(recorder.workflow.steps.count == 2)
        recorder.observe(observation([]), at: 5)
        recorder.observe(observation([]), at: 6)
        #expect(recorder.workflow.steps.last?.kind == .checkpoint)
        recorder.observe(after, at: 7)
        #expect(recorder.workflow.steps.last?.kind == .open)
        #expect(recorder.workflow.steps.last?.window?.id != first.id)
    }

    @Test func appendAndReturnToTab() {
        var recorder = WorkflowRecording(name: "Tabs", baseline: observation([]))
        var terminal = Self.terminal(.claude)
        recorder.observe(observation([("a", terminal)]), at: 0)
        terminal.panes.append(.init(tab: 1, tool: .shell, directory: "/tmp"))
        terminal.activeTab = 1
        recorder.observe(observation([("a", terminal)]), at: 1)
        terminal.panes[1].tool = .gemini
        recorder.observe(observation([("a", terminal)]), at: 2)
        terminal.activeTab = 0
        recorder.observe(observation([("a", terminal)]), at: 3)
        #expect(recorder.workflow.steps.map(\.kind) == [.open, .appendTab, .start, .chooseTab])
        #expect(recorder.workflow.arrangement.windows[0].activeTab == 0)
    }

    @Test func anUnknownStartupCanResolveWithoutRunningAnExtraCommand() {
        var recording = WorkflowRecording(name: "Slow launch", baseline: observation([]))
        recording.observe(observation([("w", Self.terminal(.unknown))]), at: 1)
        var known = Self.terminal(.gemini)
        known.panes[0].evidence = .vision
        recording.observe(observation([("w", known)]), at: 2)
        recording.observe(observation([("w", Self.terminal(.unknown))]), at: 3)
        #expect(recording.workflow.steps.count == 1)
        #expect(recording.workflow.steps.first?.window?.panes.first?.tool == .gemini)
    }

    @Test func buttonTargetsRequireANameAndStableNonSensitiveIdentifier() {
        var button = WorkflowButton(app: "Sample", bundle: "org.example.Sample", identifier: "showNavigator", name: "Show Navigator")
        #expect(button.eligible)
        for name in ["Allow", "Send", "Delete item", "Publish", "Save password", "Buy", "Run", "", "https://example.com"] {
            button.name = name
            #expect(!button.eligible)
        }
        button.name = "Inspector"
        button.identifier = ""
        #expect(!button.eligible)
        button.identifier = "id"
        button.bundle = "com.apple.systempreferences"
        #expect(!button.eligible)
    }

    @Test func boundedAndOrderedCheckpoints() {
        var recorder = WorkflowRecording(name: "Limit", baseline: observation([]))
        for i in 0...500 { recorder.checkpoint("Step \(i)", at: Double(i)) }
        #expect(recorder.full)
        #expect(recorder.workflow.steps.count == WorkflowRecording.limit)
        #expect(recorder.workflow.steps.last?.message == "Step \(WorkflowRecording.limit - 1)")
    }
}

extension WorkflowRecordingTests {
    @Test func changeOfFocusTargetsOnlyTheNewWindows() throws {
        var recorder = WorkflowRecording(name: "Window order", baseline: observation([]))
        var first = observation([("a", Self.terminal(.codex))])
        first.front = "a"
        recorder.observe(first, at: 1)
        var second = observation([("a", Self.terminal(.codex)), ("b", Self.terminal(.claude))])
        second.front = "b"
        recorder.observe(second, at: 2)
        second.front = "a"
        recorder.observe(second, at: 3)
        recorder.observe(second, at: 4)
        #expect(recorder.workflow.steps.map(\.kind) == [.open, .open, .focus])
        let plan = try DesktopReplay.prepare(recorder.workflow, on: [Self.screen])
        #expect(plan.actions.last?.title == "Bring Terminal 1 to the front")
    }

    @Test func recognizingAnUntouchedBackgroundToolIsNotAStep() {
        let base = observation([("a", Self.terminal(.unknown))])
        var recorder = WorkflowRecording(name: "Other work", baseline: base)
        var known = Self.terminal(.gemini)
        known.panes[0].evidence = .vision
        recorder.observe(observation([("a", known)]), at: 2)
        #expect(recorder.workflow.steps.isEmpty)
    }

    @Test func buildARecordedTmuxWorkspaceWithFinalPanesAndNoLiveInput() throws {
        var recorder = WorkflowRecording(name: "Panes", baseline: observation([]))
        var w = Self.terminal(.shell)
        recorder.observe(observation([("a", w)]), at: 0)
        w.layouts = [0: "101x40"]
        recorder.observe(observation([("a", w)]), at: 1)
        w.panes[0].region = CGRect(x: 0, y: 0, width: 50.0 / 101, height: 1)
        w.panes.append(.init(region: CGRect(x: 51.0 / 101, y: 0, width: 50.0 / 101, height: 1), tool: .shell, directory: "/tmp"))
        recorder.observe(observation([("a", w)]), at: 2)
        w.panes[0].tool = .codex
        w.panes[1].tool = .claude
        recorder.observe(observation([("a", w)]), at: 3)
        #expect(recorder.workflow.steps.map(\.kind) == [.open, .start])
        var checks = DesktopReplay.Checks()
        checks.tmux = "/example/tmux"
        checks.resolve = { $0 }
        let plan = try DesktopReplay.prepare(recorder.workflow, on: [Self.screen], checks: checks)
        #expect(plan.actions.last?.tmuxCommand?.contains("split-window") == true)
        #expect(plan.actions.last?.tmuxCommand?.contains("send-keys") == false)
        #expect(plan.actions.last?.detail.contains("'codex'") == true)
        #expect(plan.actions.last?.detail.contains("'claude'") == true)
        #expect(plan.notices.contains { $0.contains("Intermediate splits") })
        w.panes[1].tool = .shell
        recorder.observe(observation([("a", w)]), at: 4)
        #expect(recorder.workflow.steps.last?.kind == .checkpoint)
    }
}

extension WorkflowRecordingTests {
    @Test func recordedWaitsAreOptionalBoundedEditableAndShownBeforeApproval() throws {
        var recorder = WorkflowRecording(name: "Timing", baseline: observation([]))
        var initial = Self.terminal(.shell)
        recorder.observe(observation([("first", initial)]), at: 100)
        initial.region.origin.x = 0.1
        recorder.observe(observation([("first", initial)]), at: 102.36)
        initial.region.origin.x = 0.3
        recorder.observe(observation([("first", initial)]), at: 102.99)
        initial.panes[0].tool = .codex
        recorder.observe(observation([("first", initial)]), at: 103.41)
        recorder.observe(observation([("first", initial), ("second", Self.terminal(.shell))]), at: 901)
        var workflow = recorder.workflow
        #expect(workflow.hasPauses && workflow.keepPauses != true)
        #expect(workflow.steps.map(\.recordedPause) == [nil, 2.4, nil, 600])
        let normal = try DesktopReplay.prepare(workflow, on: [Self.screen])
        #expect(normal.actions.count == 4)
        workflow.keepPauses = true
        let decoded = try JSONDecoder().decode(RecordedWorkflow.self, from: JSONEncoder().encode(workflow))
        #expect(decoded == workflow)
        let timed = try DesktopReplay.prepare(decoded, on: [Self.screen])
        #expect(timed.actions.count == 6)
        #expect(timed.actions[1] == .pause(2.4))
        #expect(timed.actions[4] == .pause(600))
        workflow.steps[1].recordedPause = 5
        workflow.steps[3].recordedPause = nil
        let edited = try DesktopReplay.prepare(workflow, on: [Self.screen])
        #expect(edited.actions.count == 5 && edited.actions[1] == .pause(5))
        workflow.steps[1].recordedPause = 601
        #expect(throws: WorkspaceProblem.self) { try DesktopReplay.prepare(workflow, on: [Self.screen]) }
        #expect(throws: WorkspaceProblem.self) { try DesktopLibrary.Contents(workflows: [workflow]).validated() }
    }
}

extension WorkflowRecordingTests {
    private var page: WorkspaceWindow {
        WorkspaceWindow(app: "Safari", bundle: WorkspaceScripts.safari, kind: .safari, display: Self.screen.id,
                        region: CGRect(x: 0, y: 0, width: 1, height: 1), tabs: ["https://example.org/", "https://example.com/"])
    }

    @Test func navigateThenAppendATabInTheSameCopy() throws {
        var window = page
        var recording = WorkflowRecording(name: "Read docs", baseline: observation([]))
        recording.observe(observation([("web", window)]), at: 1)
        window.activeTab = 1
        window.tabs[1] = "https://example.com/docs"
        recording.observe(observation([("web", window)]), at: 2)
        window.tabs.append("https://example.org/help")
        window.activeTab = 2
        recording.observe(observation([("web", window)]), at: 3)
        window.activeTab = 1
        recording.observe(observation([("web", window)]), at: 4)
        let plan = try DesktopReplay.prepare(recording.workflow, on: [Self.screen])
        #expect(recording.workflow.steps.map(\.kind) == [.open, .pages, .pages, .pages])
        try #require(plan.actions.count == 4)
        #expect(plan.actions[1].title == "Navigate in Safari 1 · Tab 2")
        #expect(plan.actions[1].detail == "From https://example.com/\nTo https://example.com/docs\nSelect tab 2")
        #expect(plan.actions[2].detail.contains("https://example.org/help"))
        #expect(plan.actions[3].detail == "Select tab 2")
        #expect(recording.workflow.arrangement.windows.first?.tabs == window.tabs)
    }

    @Test func ambiguousChangesRemainManualAndDoNotBreakLaterReview() throws {
        for style in 0...4 {
            var window = page
            var recording = WorkflowRecording(name: "Mixed", baseline: observation([]))
            recording.observe(observation([("web", window)]), at: 1)
            switch style {
            case 0: window.tabs = ["https://example.com/new", "https://example.org/new"]
            case 1: window.tabs.removeLast()
            case 3: window.tabs.reverse()
            case 2: window.tabs[1] = "https://example.com/news" // Background tab.
            default:
                window.hasSkippedTabs = true
                window.tabs[0] = "https://example.org/docs"
            }
            recording.observe(observation([("web", window)]), at: 2)
            window.tabs.append("https://example.com/help")
            recording.observe(observation([("web", window)]), at: 6)
            #expect(recording.workflow.steps.map(\.kind) == [.open, .checkpoint, .checkpoint])
            let plan = try DesktopReplay.prepare(recording.workflow, on: [Self.screen])
            #expect(plan.actions.count == 3)
            #expect(plan.actions.dropFirst().allSatisfy { $0.bundle == nil })
        }
    }
}
