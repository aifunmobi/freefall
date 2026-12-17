import AppKit
import Foundation
import Testing
@testable import FreefallApp

struct WorkspaceScannerTests {
    private let desktop = WorkspaceDisplay(id: "left", name: "Studio", visible: CGRect(x: -1440, y: 25, width: 1440, height: 840))
    private let frame = CGRect(x: -1370, y: 45, width: 960, height: 600)

    private func source(_ bundle: String, name: String = "Terminal") -> WorkspaceSource {
        WorkspaceSource(id: 17, pid: 45, name: name, bundle: bundle, frame: frame)
    }

    @Test func onlyTheBoundInstanceAndPermittedMetadata() {
        var scope = WorkspaceScope()
        #expect(!scope.allows(bundle: "ai.freefall", pid: getpid()))
        #expect(!scope.readsMetadata(WorkspaceScripts.safari))
        #expect(scope.readsMetadata(WorkspaceScripts.terminal))
        scope.target = .init(bundle: WorkspaceScripts.terminal, pid: 123)
        #expect(scope.allows(bundle: WorkspaceScripts.terminal, pid: 123))
        #expect(!scope.allows(bundle: WorkspaceScripts.terminal, pid: 124))
        #expect(!scope.allows(bundle: WorkspaceScripts.finder, pid: 123))
        scope.includeWeb = true
        #expect(scope.readsMetadata(WorkspaceScripts.chrome))
    }

    @Test func fallBackOnlyToUniqueBounds() {
        let app = source(WorkspaceScripts.terminal)
        let a = WorkspaceScripts.Window(id: 2, bounds: frame.offsetBy(dx: -3, dy: 2))
        let b = WorkspaceScripts.Window(id: 3, bounds: frame.offsetBy(dx: 2, dy: 2))
        #expect(app.match([a])?.id == 2)
        #expect(app.match([a, b]) == nil)
        #expect(app.match([a, .init(id: 17, bounds: frame)])?.id == 17)
    }

    @Test func decodeTypedAppleEvents() throws {
        func list(_ entries: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
            let result = NSAppleEventDescriptor.list()
            for entry in entries { result.insert(entry, at: 0) }
            return result
        }
        let edge = list([-20, 29, 600, 480].map { NSAppleEventDescriptor(int32: $0) })
        let tab = list([.init(string: "/dev/ttys013"), list([.init(string: "zsh"), .init(string: "codex")]), .init(boolean: true)])
        let terminal = list([list([.init(string: "1719"), edge, list([tab]), .init(int32: 1)])])
        let result = try #require(WorkspaceScripts.decode(terminal, bundle: WorkspaceScripts.terminal).first)
        #expect(result.id == 1719)
        #expect(result.bounds == CGRect(x: -20, y: 29, width: 620, height: 451))
        #expect(result.terminalTabs == [.init(tty: "/dev/ttys013", names: ["zsh", "codex"], selected: true)])
        let links = list([.init(string: "https://example.org/?private"), .init(string: "https://example.org/"),
                          .init(string: "https://example.com/docs"), .init(string: "file:///private")])
        let browser = list([list([.init(string: "18"), edge, links, .init(int32: 3)])])
        let pages = try #require(WorkspaceScripts.decode(browser, bundle: WorkspaceScripts.chrome).first)
        #expect(pages.selected == 1)
        #expect(pages.paths == ["https://example.org/", "https://example.com/docs"])
        #expect(pages.excluded == 2)
    }

    @Test func mixedTabSnapshotKeepsFoldersAndProcessEvidence() {
        let tab = WorkspaceScripts.Window(id: 17, bounds: frame, terminalTabs: [
            .init(tty: "/dev/ttys001", names: ["login", "zsh", "codex"], selected: false),
            .init(tty: "/dev/ttys002", names: ["zsh", "tmux"], selected: true)
        ], selected: 1)
        let panes: [WorkspacePane] = [
            .init(region: CGRect(x: 0, y: 0, width: 0.49, height: 1), tool: .claude, directory: "/tmp",
                  evidence: .pane, active: true),
            .init(region: CGRect(x: 0.5, y: 0, width: 0.5, height: 1), directory: "/usr")
        ]
        let app = source(WorkspaceScripts.terminal)
        let layouts = ["/dev/ttys002": TerminalMultiplexer.Layout(raw: "100x20", panes: panes)]
        let result = app.describe(on: desktop, metadata: tab, tmux: layouts, includeWeb: false) { _, names in
            .init(tool: WorkspaceProcess.identify(names: names), directory: "/Users/example", evidence: .process)
        }
        #expect(desktop.frame(for: result.region) == frame)
        #expect(result.panes.map(\.tool) == [.codex, .claude, .unknown])
        #expect(result.panes.map(\.tab) == [0, 1, 1])
        #expect(result.panes.map(\.directory) == ["/Users/example", "/tmp", "/usr"])
        #expect(result.layouts == [1: "100x20"])
        #expect(result.activeTab == 1)
        #expect(result.needsReview)
        let inspected = WorkspaceVision.identify([
            .init(text: "OpenAI Codex", center: CGPoint(x: 0.25, y: 0.5)),
            .init(text: "Gemini CLI", center: CGPoint(x: 0.75, y: 0.5)),
            .init(text: "Run me!", center: CGPoint(x: 0.9, y: 0.1))
        ], panes: result.panes, selected: 1)
        #expect(inspected.map(\.tool) == [.codex, .claude, .gemini])
        #expect(inspected.map(\.evidence) == [.process, .pane, .vision])
        #expect(inspected.allSatisfy { $0.arguments.isEmpty && $0.program.isEmpty })
    }

    @Test @MainActor func realLocalVisionSeparatesTwoTerminalPanes() throws {
        let image = NSImage(size: NSSize(width: 1400, height: 640))
        image.lockFocus()
        NSColor.black.setFill()
        NSRect(origin: .zero, size: image.size).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor.white,
            .font: NSFont.monospacedSystemFont(ofSize: 44, weight: .semibold)
        ]
        ("OpenAI Codex" as NSString).draw(at: NSPoint(x: 20, y: 500), withAttributes: attributes)
        ("Claude Code" as NSString).draw(at: NSPoint(x: 820, y: 175), withAttributes: attributes)
        image.unlockFocus()
        let cg = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let recognized = try WorkspaceVision.identify(cg, panes: [
            .init(region: CGRect(x: 0, y: 0, width: 0.5, height: 1)),
            .init(region: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        ], selected: 0)
        #expect(recognized.map(\.tool) == [.codex, .claude])
        #expect(recognized.allSatisfy { $0.directory.isEmpty && $0.arguments.isEmpty })
    }

    @Test func unsupportedAndDeniedWindowsCannotBeSilentlyReplayed() {
        let missing = source(WorkspaceScripts.terminal).describe(on: desktop, metadata: nil, tmux: [:], error: "Denied", includeWeb: false)
        #expect(missing.needsReview && !missing.selected)
        #expect(missing.note == "Denied")
        let other = source("org.example.video").describe(on: desktop, metadata: nil, tmux: [:], includeWeb: false)
        #expect(other.kind == .unsupported && !other.selected)
        let web = source(WorkspaceScripts.chrome).describe(on: desktop, metadata: .init(id: 2, bounds: frame, paths: ["https://example.org/"]),
                                                          tmux: [:], includeWeb: false)
        #expect(web.tabs.isEmpty && !web.selected)
    }
}
