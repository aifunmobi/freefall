import AppKit
import Testing

/// Keep test windows out of the foreground and terminate only the instance
/// launched for this test. A previous fixture might still be quitting.
enum TestFixture {
    static let bundleID = "ai.freefall.fixture"

    @MainActor static func launch(_ path: String, scenario: String = "") async throws -> NSRunningApplication {
        let url = URL(fileURLWithPath: path)
        try #require(Bundle(url: url)?.bundleIdentifier == bundleID)
        for _ in 0..<20 {
            if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        try #require(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty,
                     "Another FixtureApp is running. No existing app was closed.")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.createsNewApplicationInstance = true
        config.environment = ["FIXTURE_SCENARIO": scenario, "FIXTURE_ACTIVATE": "0"]
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        guard app.bundleIdentifier == bundleID, !app.isTerminated else {
            app.terminate()
            throw CocoaError(.executableLoad)
        }
        return app
    }
}
