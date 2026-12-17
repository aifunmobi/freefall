import AppKit
import FreefallClient
import FreefallCore
import SwiftUI
import Testing
@testable import FreefallApp

struct ComposerTests {
    @Test func positionsSnapToVisibleFramesAcrossDisplays() {
        let size = CGSize(width: 406, height: 80)
        let screens = [CGRect(x: -1920, y: -150, width: 1920, height: 1080),
                       CGRect(x: 0, y: 40, width: 1280, height: 750),
                       CGRect(x: 1050, y: 880, width: 800, height: 550)]
        for area in screens {
            for position in CommandBox.Position.allCases {
                let frame = CGRect(origin: position.origin(size: size, in: area), size: size)
                #expect(area.contains(frame))
                #expect(frame.maxY == area.maxY - 12)
                #expect(CommandBox.Position.nearest(to: frame.offsetBy(dx: 13, dy: -42), in: area) == position)
            }
        }
    }

    @MainActor @Test func composerKeepsItsWidthAndGrowsDownForLongDrafts() throws {
        _ = NSApplication.shared
        let name = "ai.freefall.tests.composer.\(UUID())"
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        store.set("OpenAI", forKey: "provider")
        let state = AppState(store: store)
        state.keyIsSaved = { _ in true }
        state.chatgptSignIn = .missing
        state.onboarded = true
        state.status = .connected
        #expect(state.compactComposer && state.composerPosition == .center)
        state.composerPosition = .right
        let panel = ComposerPanel(state: state, showDetails: {})
        if let area = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(CommandBox.floatingOrigin(size: panel.frame.size, visibleFrame: area))
        }
        let expected = panel.frame.size
        #expect(panel.canBecomeKey && !panel.hidesOnDeactivate && panel.level == .floating)
        #expect(expected.width == 406 && expected.height <= 96 && expected.height >= 70)
        #expect(AppState(store: store).composerPosition == .right)
        for kind in ["idle", "typing", "listening", "working", "paused"] {
            state.draft = kind == "typing" || kind == "working" ? "Find the chart and move its legend to the right" : ""
            state.listening = kind == "listening"
            if kind == "working" {
                state.label = .working
                state.tasks = [TaskRecord(id: "1", title: "Moving the chart legend to the right", state: "active",
                                          started: Date(), mode: "background")]
            } else if kind == "paused" {
                var access = state.sessionAccess
                access.set(.screen, to: .off)
                state.applySessionAccess(access)
            }
            for scheme in [ColorScheme.light, .dark] {
                let view = ComposerView(state: state).environment(\.colorScheme, scheme)
                let host = NSHostingView(rootView: view)
                let size = host.fittingSize
                #expect(size.width == expected.width && size.height >= expected.height && size.height <= 116)
                if !state.draft.isEmpty {
                    let top = panel.frame.maxY
                    panel.resizeBar(size)
                    #expect(abs(panel.frame.maxY - top) < 2)
                }
                guard let folder = ProcessInfo.processInfo.environment["FREEFALL_TEST_ARTIFACTS"] else { continue }
                let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.isOpaque = false
                window.backgroundColor = .clear
                window.contentView = host
                window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
                host.setFrameSize(size)
                host.layoutSubtreeIfNeeded()
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let png = try #require(rep.representation(using: .png, properties: [:]))
                let file = "bar-\(kind)-\(scheme == .light ? "light" : "dark").png"
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
            }
        }
    }
}
