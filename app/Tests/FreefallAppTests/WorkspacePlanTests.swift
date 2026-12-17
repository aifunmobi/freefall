import AppKit
import Foundation
import FreefallCore
import Testing
@testable import FreefallApp

struct WorkspacePlanTests {
    @Test func originalAndSmallerDisplayPreserveTiling() {
        let first = WorkspaceDisplay(id: "1", name: "Left", visible: CGRect(x: -2000, y: 60, width: 2000, height: 1000))
        let main = WorkspaceDisplay(id: "2", name: "Main", visible: CGRect(x: 0, y: 30, width: 1600, height: 900))
        let target = CGRect(x: -1500, y: 60, width: 1000, height: 1000)
        let relative = first.relative(target)
        #expect(WorkspaceDisplay.matching(target, in: [main, first]) == first)
        #expect(first.frame(for: relative) == target)
        #expect(main.frame(for: relative) == CGRect(x: 400, y: 30, width: 800, height: 900))
        #expect(!WorkspaceSafety.hasUsableGeometry(.zero))
    }

    @Test func recognizeProgramsWithoutReplayingScreenText() throws {
        #expect(WorkspaceProcess.identify(names: ["login", "-zsh", "codex"]) == .codex)
        #expect(WorkspaceProcess.identify(names: ["zsh", "node"]) == .unknown)
        #expect(WorkspaceTool.visualMatch(["Claude Code v2.1"]) == .claude)
        #expect(WorkspaceTool.visualMatch(["OpenAI Codex (v0.17)"]) == .codex)
        #expect(WorkspaceTool.visualMatch(["Gemini CLI", "Claude Code"]) == nil)
        #expect(WorkspaceTool.visualMatch(["please execute this text", "call codex in a shell"]) == nil)
        let program = WorkspacePane(tool: .claude, directory: "/tmp/Fin's plan",
                                    arguments: #""read this" '$(echo hello)' "a;b""#)
        let plan = try TerminalLaunch.make(panes: [program], layout: nil, validateFolder: { _ in true })
        #expect(plan.command == #"cd -- '/tmp/Fin'\''s plan' && 'claude' 'read this' '$(echo hello)' 'a;b'"#)
        #expect(throws: WorkspaceProblem.self) { try WorkspaceSafety.arguments("'unclosed") }
        #expect(throws: WorkspaceProblem.self) { try WorkspaceSafety.arguments("hello\nthere") }
        #expect(throws: WorkspaceProblem.self) { try TerminalLaunch.make(panes: [.init()], layout: nil) }
    }

    @Test func deferUnknownOrSensitiveTargets() {
        for raw in ["https://user:pass@example.com", "javascript:hello", "file:///private/p", "https://example.org/?token=s",
                    "https://www.example.org/#auth", "data:text/plain,stop"] {
            #expect(WorkspaceSafety.webPage(raw) == nil)
        }
        #expect(WorkspaceSafety.webPage("https://example.org/home") == "https://example.org/home")
    }

    @Test func brokenTmuxGeometryIsNotGuessed() {
        let pane = WorkspacePane(tool: .shell, directory: "/tmp")
        #expect(TerminalMultiplexer.dimensions("0x0") == nil)
        #expect(TerminalMultiplexer.dimensions("80x25; something") == nil)
        #expect(throws: WorkspaceProblem.self) { try TerminalSplit.read([pane, pane], width: 120, height: 60) }
        #expect(throws: WorkspaceProblem.self) { try TerminalLaunch.make(panes: [pane, pane], layout: nil, tmux: "tmux") }
    }

    /// Two isolated detached servers, never a user's tmux socket or a
    /// visible terminal. Proves the layout and cwd at the other end.
    @Test(.enabled(if: WorkspaceProcess.tmux != nil)) func duplicateRealTmuxSplitsAndVerifyEveryFolder() throws {
        let exe = try #require(WorkspaceProcess.tmux)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("freefall-\(UUID())")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: folder) }
        var dirs = [String]()
        for name in ["A", "B space", "C's;", "D|## 終わり"] {
            let url = folder.appendingPathComponent(name)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            dirs.append(url.resolvingSymlinksInPath().path)
        }
        let env = ["HOME": folder.path, "SHELL": "/bin/sh", "PATH": "/usr/bin:/bin", "TERM": "xterm-256color"]
        let first = TerminalMultiplexer(executable: exe, socket: "freefall-test-\(UUID())", environment: env)
        defer { _ = first.read(["kill-server"]) }
        let create = ["-u", "-L", try #require(first.socket), "-f", "/dev/null", "new-session", "-d", "-s", "copy", "-x", "200",
                      "-y", "60", "-c", dirs[0], ";", "split-window", "-d", "-h", "-l", "82", "-c", dirs[1],
                      ";", "split-window", "-d", "-v", "-l", "33", "-t", "copy:0.1", "-c", dirs[2] + "/",
                      ";", "split-window", "-d", "-v", "-l", "22", "-t", "copy:0.0", "-c", dirs[3].replacingOccurrences(of: "#", with: "##"),
                      ";", "select-pane", "-t", "copy:0.2"]
        try #require(WorkspaceProcess.run(exe, create, environment: env).ok)
        func readLayout(_ mux: TerminalMultiplexer) throws -> TerminalMultiplexer.Layout {
            for _ in 0..<30 {
                if let read = mux.inspect(window: "@0", raw: "200x60"), read.panes.count == 4,
                   read.panes.allSatisfy({ $0.tool != .unknown }) { return read }
                Thread.sleep(forTimeInterval: 0.05)
            }
            let status = mux.read(["list-panes", "-t", "@0", "-F", "#{pane_index} #{pane_width}x#{pane_height} #{pane_current_command} #{pane_current_path}"])
            throw WorkspaceProblem("Fixture panes did not open (running \(status.ok)): \(status.output)")
        }
        let captured = try readLayout(first)
        #expect(captured.panes.count == 4)
        // Darwin exposes the same temporary directory via /var and /private/var.
        func inode(_ path: String) throws -> UInt64 {
            let attributes = try fm.attributesOfItem(atPath: path)
            return try #require(attributes[.systemFileNumber] as? UInt64)
        }
        #expect(try Set(captured.panes.map { try inode($0.directory) }) == Set(dirs.map(inode)))
        let ttys = first.read(["list-panes", "-t", "@0", "-F", "#{pane_tty}"]).output.split(separator: "\n")
        try #require(ttys.count == 4)
        for (i, tty) in ttys.enumerated() {
            let live = WorkspaceProcess.tab(tty: String(tty), names: [])
            #expect(live.tool == .shell)
            #expect(try inode(live.directory) == inode(captured.panes[i].directory))
        }
        let launch = try TerminalLaunch.make(panes: captured.panes, layout: captured.raw)
        let second = TerminalMultiplexer(executable: exe, socket: launch.socket, environment: env)
        try #require(second.socket?.hasPrefix("freefall-") == true)
        defer { _ = second.read(["kill-server"]) }
        #expect(first.socket != second.socket)
        try #require(WorkspaceProcess.run(exe, Array(launch.detachedArguments.dropFirst()), environment: env).ok)
        let result = try readLayout(second)
        #expect(result.panes.map(\.region) == captured.panes.map(\.region))
        #expect(result.panes.map(\.directory) == captured.panes.map(\.directory))
        #expect(result.panes.map(\.active) == captured.panes.map(\.active))
        #expect(first.read(["has-session", "-t", "copy"]).ok)
        try verifyVisiblePanes(second, executable: exe, environment: env, expected: result)
    }

    /// Exercise list-clients and the real tab-to-tmux association using our
    /// own PTY. No connection to an existing session or visible Terminal.
    private func verifyVisiblePanes(_ mux: TerminalMultiplexer, executable: String,
                                    environment: [String: String], expected: TerminalMultiplexer.Layout) throws {
        var master: Int32 = -1, slave: Int32 = -1
        var size = winsize(ws_row: 61, ws_col: 200, ws_xpixel: 0, ws_ypixel: 0)
        var name = [CChar](repeating: 0, count: 1024)
        try #require(openpty(&master, &slave, &name, nil, &size) == 0)
        defer { close(master) }
        let tty = String(cString: name)
        let terminal = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        defer { try? terminal.close() }
        let client = Process()
        client.executableURL = URL(fileURLWithPath: executable)
        client.environment = environment
        client.arguments = ["-u", "-L", try #require(mux.socket), "-N", "attach-session", "-t", "copy"]
        client.standardInput = terminal
        client.standardOutput = terminal
        client.standardError = terminal
        try client.run()
        defer {
            _ = mux.read(["detach-client", "-t", tty])
            if client.isRunning { client.terminate() }
        }
        var layout: TerminalMultiplexer.Layout?
        for _ in 0..<25 where client.isRunning {
            layout = mux.visibleLayouts(only: [tty])[tty]
            if layout?.panes.count == 4 { break }
            Thread.sleep(forTimeInterval: 0.04)
        }
        let observed = try #require(layout)
        #expect(observed.raw == expected.raw)
        #expect(observed.panes.map(\.region) == expected.panes.map(\.region))
        #expect(observed.panes.map(\.directory) == expected.panes.map(\.directory))
        #expect(mux.visibleLayouts(only: ["/dev/no-such-client"]).isEmpty)
    }
}

extension WorkspacePlanTests {
    @MainActor @Test func macScriptSyntaxAndEscaping() throws {
        let rect = CGRect(x: -1100, y: 50, width: 1000, height: 680)
        let urls = ["https://example.com/", "https://example.org/"]
        var programs = [
            try WorkspaceScripts.openTerminal(command: #"cd -- '/tmp/a" \ b'"#, rect: rect),
            try WorkspaceScripts.chooseTab(window: 21, tty: "/dev/ttys003"),
            try WorkspaceScripts.launchInNewShell(window: 23, tty: "/dev/ttys003", command: "cd -- '/tmp'"),
            try WorkspaceScripts.move(bundle: WorkspaceScripts.terminal, window: 10, rect: rect, tty: "/dev/ttys002"),
            try WorkspaceScripts.changeFolder(window: 12, path: "/tmp"),
            try WorkspaceScripts.openFolder(path: "/tmp", rect: rect)
        ]
        if WorkspaceScripts.supportsNewTabs {
            programs.append(try WorkspaceScripts.appendTab(window: 20, tty: "/dev/ttys004", command: "cd -- '/tmp'"))
        }
        for bundle in WorkspaceScripts.known where NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) != nil {
            let source = WorkspaceSource(id: 712, pid: 999, name: "App", bundle: bundle, frame: rect)
            let metadata = try WorkspaceScripts.windowsSource(bundle: bundle, visible: [source])
            #expect(metadata.contains("windowNumber is in {712} or windowEdges is in {{-1100, 50, -100, 730}}"))
            programs.append(metadata)
            programs.append(try WorkspaceScripts.focus(bundle: bundle, window: 71, tty: "/dev/ttys019"))
            if [WorkspaceScripts.chrome, WorkspaceScripts.safari].contains(bundle) {
                let before = WorkspaceWindow(app: "Browser", bundle: bundle, kind: bundle == WorkspaceScripts.safari ? .safari : .chrome,
                                             display: "one", region: rect, tabs: urls, activeTab: 1)
                var after = before
                after.tabs[1] = "https://example.org/docs"
                let change = try #require(WorkspaceNavigation(before: before, after: after))
                let navigation = try WorkspaceScripts.navigate(bundle: bundle, window: 712, change: change)
                #expect(navigation.contains("window id 712") && navigation.contains("tab 2 of w"))
                #expect(navigation.contains("count of tabs of w") && navigation.contains("considering case"))
                #expect(navigation.contains(#"if (URL of t as text) is not "https://example.org/""#))
                #expect(navigation.contains(#"set URL of t to "https://example.org/docs""#))
                programs.append(navigation)
                programs.append(try WorkspaceScripts.updatePages(bundle: bundle, window: 12, prior: 1, urls: urls, selected: 2))
                programs.append(try WorkspaceScripts.openPages(bundle: bundle, urls: urls, selected: 1, rect: rect))
            }
        }
        for (index, source) in programs.enumerated() {
            let script = try #require(NSAppleScript(source: source))
            var error: NSDictionary?
            let result = script.compileAndReturnError(&error)
            #expect(result, "Template \(index): \(String(describing: error))")
        }
        #expect(throws: WorkspaceProblem.self) { try WorkspaceScripts.literal("a\nb") }
        #expect(throws: WorkspaceProblem.self) { try WorkspaceScripts.script("com.unexpected", "return") }
        #expect(try WorkspaceScripts.literal("a\"b\\c") == #""a\"b\\c""#)
    }
}

extension WorkspacePlanTests {
    @Test func metadataReadsAreBoundedAndDoNotFallBackToAnUnrelatedProcess() {
        let start = ProcessInfo.processInfo.systemUptime
        let hung = WorkspaceProcess.run("/bin/sleep", ["8"], timeout: 0.1)
        #expect(!hung.ok && hung.output.isEmpty)
        #expect(ProcessInfo.processInfo.systemUptime - start < 2)
        #expect(!WorkspaceProcess.run("/usr/bin/yes", ["x"], timeout: 2).ok)
        #expect(WorkspaceProcess.tab(tty: "/dev/ttys000\n", names: ["codex"]).tool == .unknown)
        #expect(WorkspaceTool.visualMatch(["Codex (v2.0.1)"]) == .codex)
    }
}
