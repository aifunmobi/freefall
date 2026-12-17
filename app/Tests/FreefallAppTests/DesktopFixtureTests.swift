import AppKit
import FreefallClient
import ScreenCaptureKit
import Testing
@testable import FreefallApp

/// Explicitly opt in to reading the two-pane test fixture. No microphone,
/// API connection, Apple events or posted input. The screenshot, when the
/// test runner already has permission, is restricted to the fixture window.
@MainActor @Suite(.serialized)
struct DesktopFixtureTests {
    static let enabled = ProcessInfo.processInfo.environment["FREEFALL_E2E_WORKSPACE"] == "1" && AXIsProcessTrusted()
    static let identifier = "ai.freefall.fixture"

    @Test(.enabled(if: DesktopFixtureTests.enabled))
    func inspectOnlyOurTestWindow() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("build/FixtureApp.app")
        try #require(Bundle(url: url)?.bundleIdentifier == Self.identifier)
        try #require(NSRunningApplication.runningApplications(withBundleIdentifier: Self.identifier).isEmpty)
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        options.createsNewApplicationInstance = true
        options.environment = ["FIXTURE_SCENARIO": "desktop", "FIXTURE_ACTIVATE": "0"]
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: options)
        try #require(app.bundleIdentifier == Self.identifier)
        defer { if !app.isTerminated { app.terminate() } }
        let pid = app.processIdentifier
        let rootNode = AXNode.application(pid: pid)
        var frame: CGRect?
        for _ in 0..<60 {
            try await Task.sleep(nanoseconds: 80_000_000)
            if let value = rootNode.windows.first?.frame, value.width > 550 { frame = value; break }
        }
        let bounds = try #require(frame)
        let source = WorkspaceSource(id: 1, pid: pid, name: "FixtureApp", bundle: Self.identifier, frame: bounds)
        let win = try #require(DesktopInspection.matching(source))
        let parts = DesktopInspection.sections(win, frame: bounds, terminal: true)
        try #require(parts.count == 2)
        #expect(parts[0].region.midX < 0.5 && parts[1].region.midX > 0.5)
        #expect(parts.allSatisfy { $0.kind == .terminal })
        print("Fixture AX verified two independent pane bounds")
        guard CGPreflightScreenCaptureAccess() else {
            print("Fixture pixel check skipped. Test runner does not have Screen Recording permission.")
            return
        }
        let scope = WorkspaceScope(target: .init(bundle: Self.identifier, pid: pid))
        let desktop = try await WorkspaceScanner.observe(scope: scope, vision: true) {
            guard !app.isTerminated, app.processIdentifier == pid else { throw CancellationError() }
        }
        try #require(desktop.windows.count == 1)
        let item = desktop.windows[0]
        #expect(item.value.bundle == Self.identifier && item.value.kind == .unsupported)
        #expect(item.value.sections?.count == 2)
        let available = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let captured = try #require(available.windows.first {
            $0.owningApplication?.processID == pid && $0.owningApplication?.bundleIdentifier == Self.identifier
                && "\(pid)/\($0.windowID)" == item.key
        })
        let panes = parts.map { WorkspacePane(region: $0.region) }
        let known = await WorkspaceVision.inspect(captured, pid: pid, panes: panes, selected: 0)
        #expect(known.map(\.tool) == [.codex, .claude])
        #expect(known.allSatisfy { $0.arguments.isEmpty && $0.directory.isEmpty })
        print("Fixture pixels checked with ScreenCaptureKit and Apple Vision")
    }
}
