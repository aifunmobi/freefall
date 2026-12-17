import AppKit
import Testing
@testable import FreefallApp

@MainActor
struct DesktopReplayTests {
    private var screen: WorkspaceDisplay { WorkflowRecordingTests.screen }
    private var example: RecordedWorkflow { .example(display: screen, folder: "/tmp") }

    private func created(_ n: Int) -> NSAppleEventDescriptor {
        let reply = NSAppleEventDescriptor.list()
        reply.insert(.init(string: "\(n + 700)"), at: 0)
        reply.insert(.init(string: "/dev/ttys00\(n)"), at: 0)
        return reply
    }

    private func driver(_ events: @escaping ReplayDriver.Script) -> ReplayDriver {
        ReplayDriver(send: events, pid: { _ in 123 }, installed: { _ in true }, geometry: { [screen] in [screen] },
                     checkFrame: false, executable: { _ in true }, delay: 0)
    }

    @Test func threeLaunchesAndThreeMovesUseTheReviewedCommandsAndTheirOwnWindowIDs() async throws {
        var original = example
        var checks = DesktopReplay.Checks()
        checks.resolve = { "/mock/bin/" + $0 }
        let plan = try DesktopReplay.prepare(original, on: [screen], checks: checks)
        #expect(plan.actions.count == 6)
        let tools = ["codex", "claude", "gemini"]
        original.steps[0].window?.panes[0].tool = .custom
        original.steps[0].window?.panes[0].program = "edited-after-review"
        var sources = [String](), progress = [Int]()
        let run = driver { source in
            sources.append(source)
            if sources.count <= 3 { return created(sources.count) }
            return .init(string: String(700 + sources.count - 3))
        }
        try await run.run(plan, validate: {}, progress: { progress.append($0) }, checkpoint: { _ in Issue.record("Unexpected pause") })
        #expect(progress == Array(0...5) && sources.count == 6)
        for i in 0..<3 {
            let command = "cd -- '/tmp' && '/mock/bin/\(tools[i])'"
            #expect(plan.actions[i].detail.contains(command))
            #expect(sources[i].contains("do script \"\(command)\""))
            #expect(!sources[i].contains("edited-after-review"))
            #expect(sources[3+i].contains("window id \(701+i)"))
            #expect(sources[3+i].contains("/dev/ttys00\(i+1)"))
            #expect(sources[3+i].contains("{\(600*i), 25, \(600*(i+1)), 925}"))
        }
        await #expect(throws: WorkspaceProblem.self) {
            try await run.run(plan, validate: {}, progress: { _ in }, checkpoint: { _ in })
        }
        #expect(sources.count == 6)
    }

    @Test func incompletePlansFailBeforeAnyAction() throws {
        var w = example
        w.steps[2].window?.panes[0].directory = "/never"
        var checks = DesktopReplay.Checks()
        checks.exists = { $0 == "/tmp" }
        #expect(throws: WorkspaceProblem.self) { try DesktopReplay.prepare(w, on: [screen], checks: checks) }
        w = example
        w.steps.swapAt(0, 3)
        #expect(throws: WorkspaceProblem.self) { try DesktopReplay.prepare(w, on: [screen]) }
        w = example
        w.steps[5].window?.bundle = WorkspaceScripts.finder
        #expect(throws: WorkspaceProblem.self) { try DesktopReplay.prepare(w, on: [screen]) }
        w = example
        w.steps.append(w.steps[0])
        #expect(throws: WorkspaceProblem.self) { try DesktopReplay.prepare(w, on: [screen]) }
        w = example
        w.steps.append(.init(kind: .start, window: w.steps[0].window))
        #expect(throws: WorkspaceProblem.self) { try DesktopReplay.prepare(w, on: [screen]) }
        w = example
        w.steps.append(.init(kind: .pause, seconds: .infinity))
        #expect(throws: WorkspaceProblem.self) { try DesktopReplay.prepare(w, on: [screen]) }
    }

    @Test func noActionAfterPermissionLossOrUnknownResult() async throws {
        let plan = try DesktopReplay.prepare(example, on: [screen])
        var count = 0
        let first = driver { _ in count += 1; return created(count) }
        await #expect(throws: WorkspaceProblem.self) {
            try await first.run(plan, validate: {
                if count >= 2 { throw WorkspaceProblem("Expired") }
            }, progress: { _ in }, checkpoint: { _ in })
        }
        #expect(count == 2)
        count = 0
        let duplicate = driver { _ in count += 1; return created(1) }
        await #expect(throws: WorkspaceProblem.self) {
            try await duplicate.run(plan, validate: {}, progress: { _ in }, checkpoint: { _ in })
        }
        #expect(count == 2)
        count = 0
        let invalid = driver { _ in count += 1; return NSAppleEventDescriptor(string: "unidentified") }
        await #expect(throws: WorkspaceProblem.self) {
            try await invalid.run(plan, validate: {}, progress: { _ in }, checkpoint: { _ in })
        }
        #expect(count == 1)
    }

    @Test func abortsOnMissingAppOrDisplayBeforeFirstCommand() async throws {
        let plan = try DesktopReplay.prepare(example, on: [screen])
        for present in [true, false] {
            let driver = ReplayDriver(send: { _ in Issue.record("sent command"); return self.created(1) },
                                      installed: { _ in !present }, geometry: { present ? [self.screen] : [] })
            await #expect(throws: WorkspaceProblem.self) {
                try await driver.run(plan, validate: {}, progress: { _ in }, checkpoint: { _ in })
            }
        }
    }

    @Test func useOnlyTheNewTabsTTYAndHonorTheCheckpoint() async throws {
        var initial = WorkflowRecordingTests.terminal(.codex)
        initial.panes.append(.init(tab: 1, tool: .shell, directory: "/tmp"))
        var tool = initial
        tool.activeTab = 1
        tool.panes.removeFirst()
        tool.panes[0].tool = .gemini
        let w = RecordedWorkflow(name: "Tabs", displays: [screen], steps: [
            .init(kind: .open, window: initial), .init(kind: .checkpoint, message: "Check the first window"),
            .init(kind: .start, window: tool)
        ])
        var checks = DesktopReplay.Checks()
        checks.supportsTabs = true
        let plan = try DesktopReplay.prepare(w, on: [screen], checks: checks)
        var sources = [String](), paused = false
        let driver = driver { source in
            sources.append(source)
            switch sources.count {
            case 1: return created(1)
            case 2: return .init(string: "/dev/ttys002")
            default: return .init(boolean: true)
            }
        }
        try await driver.run(plan, validate: {}, progress: { _ in }, checkpoint: { text in
            #expect(sources.count == 3)
            #expect(text == "Check the first window")
            paused = true
        })
        #expect(paused && sources.count == 4)
        #expect(sources[3].contains("busy of t") && sources[3].contains("/dev/ttys002"))
        #expect(!sources[3].contains("/dev/ttys001"))
        checks.supportsTabs = false
        let fallback = try DesktopReplay.prepare(w, on: [screen], checks: checks)
        #expect(fallback.notices.count == 1)
        #expect(fallback.actions[1].title == "Open Terminal 2")
        #expect(fallback.actions.last?.title == "Run in Terminal 2 · Tab 1")
    }

    @Test func rewritesOnMissingDisplayAndListsOnlySelectedWindows() throws {
        var copy = example.arrangement
        copy.windows[1].selected = false
        let other = WorkspaceDisplay(id: "external", name: "External", visible: CGRect(x: 10, y: 20, width: 1440, height: 900))
        let plan = try DesktopReplay.prepare(copy, on: [other])
        #expect(plan.actions.count == 2 && plan.notices.count == 1)
        #expect(plan.actions[0].detail.contains("480 × 900 pt at (10, 20)"))
        #expect(plan.actions[1].detail.contains("480 × 900 pt at (970, 20)"))
        #expect(!plan.actions.contains(where: { $0.detail.contains("claude") }))
    }
}

extension DesktopReplayTests {
    @Test func preflightStopsBeforeFirstWindowIfAnyProgramIsMissing() async throws {
        var checks = DesktopReplay.Checks()
        checks.resolve = { $0 == "claude" ? nil : "/fake/bin/\($0)" }
        let plan = try DesktopReplay.prepare(example, on: [screen], checks: checks)
        #expect(plan.missing == ["claude"])
        #expect(plan.actions[0].detail.contains("/fake/bin/codex"))
        var calls = 0
        let driver = ReplayDriver(send: { _ in calls += 1; return created(1) },
                                  installed: { _ in true }, geometry: { [screen] in [screen] },
                                  executable: { $0.hasPrefix("/") }, delay: 0)
        await #expect(throws: WorkspaceProblem.self) {
            try await driver.run(plan, validate: {}, progress: { _ in }, checkpoint: { _ in })
        }
        #expect(calls == 0)
        #expect(WorkspaceProcess.executable("/bin/sh") == "/bin/sh")
        #expect(WorkspaceProcess.executable("../sh") == nil)
        #expect(WorkspaceProcess.executable(".") == nil)
    }
}

extension DesktopReplayTests {
    /// An optional, read-only integration check. No shell, agent, account
    /// command or visible terminal is started by this test.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FREEFALL_VERIFY_LOCAL_CLIS"] == "1"))
    func theThreeInstalledToolsResolveBeforeApproval() throws {
        let prepared = try DesktopReplay.prepare(example, on: [screen])
        try #require(prepared.missing.isEmpty)
        #expect(Set(prepared.programs.map { ($0 as NSString).lastPathComponent }) == ["codex", "claude", "gemini"])
        #expect(prepared.programs.allSatisfy { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) })
        for (step, name) in zip(prepared.actions, ["codex", "claude", "gemini"]) {
            #expect(step.detail.contains("/" + name + "'"))
        }
    }
}

extension DesktopReplayTests {
    @Test func removingAPaneFolderAfterReviewBlocksEverything() async throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        var workflow = example
        var window = try #require(workflow.steps[2].window)
        window.panes[0].region = CGRect(x: 0, y: 0, width: 0.49, height: 1)
        window.panes.append(.init(region: CGRect(x: 0.5, y: 0, width: 0.5, height: 1),
                                  tool: .shell, directory: directory.path))
        window.layouts = [0: "100x24"]
        workflow.steps[2].window = window
        var checks = DesktopReplay.Checks()
        checks.tmux = "/fake/bin/tmux"
        let plan = try DesktopReplay.prepare(workflow, on: [screen], checks: checks)
        #expect(plan.actions[2].folders == ["/tmp", directory.path])
        try fm.removeItem(at: directory)
        var count = 0
        let run = driver { _ in count += 1; return created(count) }
        await #expect(throws: WorkspaceProblem.self) {
            try await run.run(plan, validate: {}, progress: { _ in }, checkpoint: { _ in })
        }
        #expect(count == 0)
    }

    @Test func revalidateProgramsAfterManualCheckpoint() async throws {
        var workflow = example
        workflow.steps.insert(.init(kind: .checkpoint, message: "Wait here"), at: 1)
        var checks = DesktopReplay.Checks()
        checks.resolve = { "/fake/bin/" + $0 }
        let plan = try DesktopReplay.prepare(workflow, on: [screen], checks: checks)
        var removed = false
        var count = 0
        let run = ReplayDriver(send: { _ in count += 1; return created(count) },
                               pid: { _ in 123 }, installed: { _ in true }, geometry: { [screen] in [screen] },
                               checkFrame: false, executable: { !removed || !$0.hasSuffix("/claude") }, delay: 0)
        await #expect(throws: WorkspaceProblem.self) {
            try await run.run(plan, validate: {}, progress: { _ in }, checkpoint: { _ in removed = true })
        }
        #expect(removed && count == 1)
    }
}

extension DesktopReplayTests {
    /// Exercise a full demonstration and the exact shell commands that would
    /// go to Terminal. Each local stand-in just echoes its name, cwd and argv.
    /// No genuine agent, Apple Event, user profile or network connection.
    @Test func recordingToThreeShellsUsesTheReviewedFoldersAndLiteralArguments() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("freefall-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let tools: [WorkspaceTool] = [.codex, .claude, .gemini]
        let dirs = ["project with spaces", "Fin's clone", "work #3"].map { root.appendingPathComponent($0).path }
        let fixture = "#!/bin/sh\nprintf '%s\\n' \"${0##*/}\" \"$PWD\" \"$#\" \"$@\"\n"
        var view = ObservedDesktop(displays: [screen], windows: [])
        var recording = WorkflowRecording(name: "Observe to replay", baseline: view)
        for (index, tool) in tools.enumerated() {
            try fm.createDirectory(atPath: dirs[index], withIntermediateDirectories: false)
            let path = root.appendingPathComponent(tool.rawValue)
            try fixture.write(to: path, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
            view.windows.append(.init(key: "fixture-\(index)", value: WorkflowRecordingTests.terminal(.shell, dirs[index])))
            recording.observe(view, at: Double(3 * index))
            view.windows[index].value.panes[0].tool = tool
            recording.observe(view, at: Double(3 * index + 1))
        }
        for index in tools.indices {
            view.windows[index].value.region = CGRect(x: Double(index) / 3, y: 0, width: 1.0 / 3, height: 1)
            recording.observe(view, at: 12 + Double(index))
        }
        var flow = recording.workflow
        try #require(flow.steps.map(\.kind) == [.open, .start, .open, .start, .open, .start, .place, .place, .place])
        // These arguments are explicitly edited, never extracted from screen text.
        for i in [1, 3, 5] { flow.steps[i].window?.panes[0].arguments = #""two words" '$(echo unintended)' "a;b" "" "Fin's""# }
        var checks = DesktopReplay.Checks()
        checks.resolve = { root.appendingPathComponent($0).path }
        let plan = try DesktopReplay.prepare(flow, on: [screen], checks: checks)
        let environment = ["HOME": root.path, "ZDOTDIR": root.path, "PATH": "/usr/bin:/bin"]
        var events = [String]()
        let run = driver { source in
            let index = events.count
            events.append(source)
            let action = plan.actions[index]
            switch action {
            case .terminal(_, _, let launch):
                #expect(source.contains(try WorkspaceScripts.literal(launch.command)))
                #expect(WorkspaceProcess.run("/bin/zsh", ["-f", "-c", launch.command], environment: environment).ok)
                return created(index / 2 + 1)
            case .launch(_, _, let launch):
                let i = index / 2
                #expect(source.contains(try WorkspaceScripts.literal(launch.command)))
                #expect(source.contains("window id \(701+i)") && source.contains("/dev/ttys00\(i+1)"))
                let result = WorkspaceProcess.run("/bin/zsh", ["-f", "-c", launch.command], environment: environment)
                #expect(result.ok)
                #expect(result.output.components(separatedBy: "\n") == [
                    tools[i].rawValue, dirs[i], "5", "two words", "$(echo unintended)", "a;b", "", "Fin's", ""
                ])
                return .init(boolean: true)
            case .place(let target, let rect):
                #expect(target.number == index - 5)
                #expect(rect.width == 600 && rect.minX == CGFloat(index - 6) * 600)
                return .init(string: "\(700 + target.number)")
            default: throw WorkspaceProblem("Unexpected action")
            }
        }
        try await run.run(plan, validate: {}, progress: { _ in }, checkpoint: { _ in Issue.record("Unexpected checkpoint") })
        #expect(events.count == 9)
    }
}

extension DesktopReplayTests {
    @Test func browserNavigationIsBoundToTheNewWindowAndFailsOnChangedState() async throws {
        let initial = WorkspaceWindow(app: "Chrome", bundle: WorkspaceScripts.chrome, kind: .chrome,
                                      display: screen.id, region: CGRect(x: 0, y: 0, width: 1, height: 1),
                                      tabs: ["https://example.org/first", "https://example.com/"])
        var next = initial
        next.tabs[0] = "https://example.org/second"
        var last = next
        last.activeTab = 1
        let flow = RecordedWorkflow(name: "Browser", displays: [screen], steps: [
            .init(kind: .open, window: initial), .init(kind: .pages, window: next), .init(kind: .pages, window: last)
        ])
        let plan = try DesktopReplay.prepare(flow, on: [screen])
        try #require(plan.actions.count == 3)
        var sources = [String]()
        let browser = driver { script in
            sources.append(script)
            if sources.count == 1 { return .init(string: "845") }
            // Simulate a redirect. The template raises before setting a URL.
            throw WorkspaceProblem("Page has changed")
        }
        await #expect(throws: WorkspaceProblem.self) {
            try await browser.run(plan, validate: {}, progress: { _ in }, checkpoint: { _ in })
        }
        try #require(sources.count == 2)
        let navigate = sources[1]
        #expect(navigate.contains("window id 845") && navigate.contains("mode of w is not \"normal\""))
        #expect(navigate.contains("count of tabs of w) is not 2"))
        let check = try #require(navigate.range(of: #"if (URL of t as text) is not "https://example.org/first""#))
        let set = try #require(navigate.range(of: #"set URL of t to "https://example.org/second""#))
        #expect(check.upperBound < set.lowerBound)
        #expect(!navigate.contains("make new window"))
        var edited = flow
        edited.steps[1].window?.tabs[0] = "https://example.org/second?private"
        #expect(throws: WorkspaceProblem.self) { try DesktopReplay.prepare(edited, on: [screen]) }
    }
}
