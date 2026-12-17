import AppKit
import FreefallClient
import FreefallCore
@preconcurrency import ScreenCaptureKit
import Vision

extension WorkspaceDisplay {
    /// AppKit origins are bottom left. WindowServer, accessibility and
    /// Apple Events all use global points measured from the top left.
    static func current() -> [Self] {
        let top = CGDisplayBounds(CGMainDisplayID()).height
        return NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let r = screen.visibleFrame
            let id = CGDisplayCreateUUIDFromDisplayID(number.uint32Value).map {
                CFUUIDCreateString(nil, $0.takeRetainedValue()) as String
            } ?? number.stringValue
            return WorkspaceDisplay(id: id, name: screen.localizedName,
                                    visible: CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height))
        }
    }
}

struct WorkspaceScope: Equatable, Sendable {
    struct Target: Equatable, Sendable {
        var bundle: String
        var pid: pid_t
    }
    var target: Target?
    var includeWeb = false
    var includeDocuments = false
    var clickTarget: Target?

    func allows(bundle: String, pid: pid_t) -> Bool {
        !bundle.isEmpty && pid > 0 && pid != getpid() && (target == nil || target == Target(bundle: bundle, pid: pid))
    }

    func readsMetadata(_ bundle: String) -> Bool {
        WorkspaceScripts.known.contains(bundle) && (includeWeb || ![WorkspaceScripts.chrome, WorkspaceScripts.safari].contains(bundle))
    }
}

/// Keep only positive matches from a small set of program names. Text is
/// never put into a plan, a shell, a log, the pasteboard or a provider call.
enum WorkspaceVision {
    struct Line {
        var text: String
        var center: CGPoint   // Normalized from the upper left
    }

    static func identify(_ lines: [Line], panes: [WorkspacePane], selected: Int) -> [WorkspacePane] {
        panes.map { pane in
            guard pane.tab == selected, pane.tool == .unknown else { return pane }
            let words = lines.filter { pane.region.contains($0.center) }.map(\.text)
            guard let tool = WorkspaceTool.visualMatch(words) else { return pane }
            var copy = pane
            copy.tool = tool
            copy.evidence = .vision
            return copy
        }
    }

    static func identify(_ image: CGImage, panes: [WorkspacePane], selected: Int) throws -> [WorkspacePane] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        request.customWords = ["Codex", "Claude Code", "Gemini CLI", "OpenCode", "Ollama"]
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        let words = (request.results ?? []).prefix(1000).compactMap { observation -> Line? in
            guard let line = observation.topCandidates(1).first?.string else { return nil }
            let box = observation.boundingBox
            return Line(text: line, center: CGPoint(x: box.midX, y: 1 - box.midY))
        }
        return identify(words, panes: panes, selected: selected)
    }

    static func inspect(_ window: SCWindow, pid: pid_t, panes: [WorkspacePane], selected: Int) async -> [WorkspacePane] {
        guard !Task.isCancelled, panes.contains(where: { $0.tab == selected && $0.tool == .unknown }),
              SecureFieldMask.shared.verdict(.app(pid)) == .mask([]) else { return panes }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = min(2, 2400 / max(1, max(window.frame.width, window.frame.height)))
        config.width = max(1, Int(window.frame.width * scale))
        config.height = max(1, Int(window.frame.height * scale))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.capturesAudio = false
        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            guard !Task.isCancelled, SecureFieldMask.shared.verdict(.app(pid)) == .mask([]) else { return panes }
            return try identify(image, panes: panes, selected: selected)
        } catch {
            return panes
        }
    }
}

/// A WindowServer observation has no title or document text. Its key lasts
/// only until the recorder stops. Bounds are a fallback if an application's
/// AppleScript id differs from the public window number.
struct WorkspaceSource: Sendable {
    var id: Int
    var pid: pid_t
    var name: String
    var bundle: String
    var frame: CGRect
    var key: String { "\(pid)/\(id)" }

    func match(_ windows: [WorkspaceScripts.Window]) -> WorkspaceScripts.Window? {
        if let match = windows.first(where: { $0.id == id }) { return match }
        let possible = windows.filter { w in
            abs(w.bounds.minX - frame.minX) < 5 && abs(w.bounds.minY - frame.minY) < 5
                && abs(w.bounds.width - frame.width) < 5 && abs(w.bounds.height - frame.height) < 5
        }
        return possible.count == 1 ? possible.first : nil
    }

    func describe(on display: WorkspaceDisplay, metadata: WorkspaceScripts.Window?,
                  tmux: [String: TerminalMultiplexer.Layout], error: String? = nil, includeWeb: Bool,
                  readTab: (String, [String]) -> WorkspacePane = { WorkspaceProcess.tab(tty: $0, names: $1) }) -> WorkspaceWindow {
        var result = WorkspaceWindow(app: name, bundle: bundle, kind: .unsupported, display: display.id,
                                     region: display.relative(frame), selected: false)
        let missing = error ?? "Couldn’t match this window to an app window. Check Automation access."
        switch bundle {
        case WorkspaceScripts.terminal:
            result.kind = .terminal
            guard let metadata, !metadata.terminalTabs.isEmpty else {
                result.panes = [WorkspacePane(active: true)]
                result.note = missing
                return result
            }
            result.activeTab = metadata.selected
            for (index, tab) in metadata.terminalTabs.enumerated() {
                if let layout = tmux[tab.tty] {
                    result.layouts[index] = layout.raw
                    for var pane in layout.panes {
                        pane.tab = index
                        result.panes.append(pane)
                    }
                } else {
                    var pane = readTab(tab.tty, tab.names)
                    pane.tab = index
                    result.panes.append(pane)
                    if tab.names.contains(where: { $0.lowercased().hasPrefix("tmux") }) {
                        result.note = "Couldn’t read this tmux session. Check its socket and pane layout."
                    }
                }
            }
            if metadata.terminalTabs.count > 1 && !WorkspaceScripts.supportsNewTabs {
                result.note = "This Terminal version needs one window per tab. The review shows each new window."
            }
            result.selected = true
        case WorkspaceScripts.finder:
            guard let folder = metadata?.paths.first else {
                result.note = error ?? "This Finder window doesn’t identify a folder."
                return result
            }
            result.kind = .finder
            result.page = folder
            result.selected = true
        case WorkspaceScripts.safari, WorkspaceScripts.chrome:
            guard includeWeb else {
                result.note = "Page capture is off. Enable browser tabs before capturing to include pages."
                return result
            }
            guard let metadata, !metadata.paths.isEmpty else {
                result.note = error ?? "No eligible web pages. Private Chrome windows and URLs with queries or fragments are skipped."
                return result
            }
            result.kind = bundle == WorkspaceScripts.safari ? .safari : .chrome
            result.tabs = metadata.paths
            result.activeTab = metadata.selected
            result.selected = true
            result.hasSkippedTabs = metadata.excluded > 0
            if metadata.excluded > 0 { result.note = "Skipped \(metadata.excluded) ineligible tab(s)." }
        default:
            result.note = "Layout only. This app doesn’t support automatic duplication yet."
        }
        return result
    }
}

enum WorkspaceScanner {
    struct Candidate {
        var window: SCWindow
        var source: WorkspaceSource
        var display: WorkspaceDisplay
    }

    /// Capture the current Space. Enumerate front to back, then return back
    /// to front so the last new window corresponds to the frontmost original.
    static func observe(scope: WorkspaceScope, vision: Bool,
                        permission: @escaping @MainActor () throws -> Void) async throws -> ObservedDesktop {
        try await permission()
        let displays = await MainActor.run { WorkspaceDisplay.current() }
        guard !displays.isEmpty else { throw WorkspaceProblem("No desktop is available. Unlock your Mac and try again.") }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            throw WorkspaceProblem("Allow Freefall in System Settings → Privacy & Security → Screen & System Audio Recording.")
        }
        try Task.checkCancellation()
        try await permission()
        let ordered = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]])?
            .compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.intValue } ?? []
        var rank: [Int: Int] = [:]
        for (i, id) in ordered.enumerated() { rank[id] = i }
        let frontPID = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        var candidates = content.windows.compactMap { w -> Candidate? in
            guard let app = w.owningApplication, scope.allows(bundle: app.bundleIdentifier, pid: app.processID),
                  w.isOnScreen, w.windowLayer == 0, w.frame.width >= 100, w.frame.height >= 60,
                  let display = WorkspaceDisplay.matching(w.frame, in: displays),
                  !["com.apple.dock", "com.apple.WindowManager", "com.apple.controlcenter",
                    "com.apple.systemuiserver", "com.apple.notificationcenterui", "com.apple.loginwindow"].contains(app.bundleIdentifier)
            else { return nil }
            let source = WorkspaceSource(id: Int(w.windowID), pid: app.processID, name: app.applicationName,
                                         bundle: app.bundleIdentifier, frame: w.frame)
            return Candidate(window: w, source: source, display: display)
        }
        candidates.sort { (rank[$0.source.id] ?? Int.max) < (rank[$1.source.id] ?? Int.max) }
        guard candidates.count <= 100 else { throw WorkspaceProblem("Over 100 windows are visible. Choose one app in Private mode.") }
        var metadata: [String: [WorkspaceScripts.Window]] = [:], problems: [String: String] = [:]
        for bundle in WorkspaceScripts.known where scope.readsMetadata(bundle) {
            let visible = candidates.filter { $0.source.bundle == bundle }.map(\.source)
            let owners = Set(visible.map(\.pid))
            guard !owners.isEmpty else { continue }
            try Task.checkCancellation()
            try await permission()
            do {
                metadata[bundle] = try await MainActor.run {
                    let instances = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
                    guard instances.count == 1, owners == [instances[0].processIdentifier] else {
                        throw WorkspaceProblem("Several app instances are running. Choose a single instance first.")
                    }
                    return try WorkspaceScripts.metadata(bundle, visible: visible)
                }
            } catch { problems[bundle] = error.localizedDescription }
        }
        let terminal = WorkspaceScripts.terminal
        let ttys = Set(candidates.filter { $0.source.bundle == terminal }
            .compactMap { $0.source.match(metadata[terminal] ?? []) }
            .flatMap { $0.terminalTabs.map(\.tty) })
        let tmux = WorkspaceProcess.tmux.map { WorkspaceSockets.shared.visible(executable: $0, ttys: ttys) } ?? [:]
        let front = candidates.first(where: { $0.source.pid == frontPID })?.source.key
        var observed = ObservedDesktop(displays: displays, windows: [], front: front)
        for candidate in candidates.reversed() {
            try Task.checkCancellation()
            try await permission()
            let source = candidate.source
            let info = source.match(metadata[source.bundle] ?? [])
            var window = source.describe(on: candidate.display, metadata: info, tmux: tmux,
                                         error: problems[source.bundle], includeWeb: scope.includeWeb)
            if ![WorkspaceScripts.safari, WorkspaceScripts.chrome, WorkspaceScripts.finder].contains(source.bundle) {
                DesktopInspection.inspect(source, window: &window, includeDocuments: scope.includeDocuments, layout: vision)
            }
            if vision && window.kind == .terminal {
                window.panes = await WorkspaceVision.inspect(candidate.window, pid: source.pid,
                                                             panes: window.panes, selected: window.activeTab)
            }
            observed.windows.append(.init(key: source.key, value: window))
        }
        try await permission()
        return observed
    }
}
