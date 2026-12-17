import AppKit
import FreefallClient

/// Descriptions are selected from role names. Never store an AX value,
/// tab title, field label or arbitrary document text to label a pane.
struct WorkspaceSection: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case editor = "Editor"
        case list = "List"
        case table = "Table"
        case sidebar = "Sidebar"
        case web = "Web content"
        case terminal = "Terminal"
        case group = "Pane"

        static func from(_ role: String) -> Kind? {
            switch role {
            case kAXTextAreaRole: return .editor
            case kAXOutlineRole: return .sidebar
            case kAXTableRole: return .table
            case kAXListRole: return .list
            case "AXWebArea": return .web
            default: return nil
            }
        }
    }
    var kind: Kind
    var region: CGRect

    static func normalize(_ r: CGRect, inside frame: CGRect) -> CGRect? {
        let area = r.intersection(frame)
        guard !area.isNull, area.width >= 40, area.height >= 40,
              area.width * area.height >= frame.width * frame.height * 0.012 else { return nil }
        return CGRect(x: (area.minX - frame.minX) / frame.width, y: (area.minY - frame.minY) / frame.height,
                      width: area.width / frame.width, height: area.height / frame.height)
    }

    /// Prefer leaf panes to their enclosing split-group items. An ordinary
    /// scroll view may report its own table at almost identical bounds.
    static func distinct(_ candidates: [WorkspaceSection]) -> [WorkspaceSection] {
        var result = [WorkspaceSection]()
        for item in candidates where WorkspaceSafety.hasUsableGeometry(item.region) {
            let contained = result.contains { previous in
                let area = previous.region.intersection(item.region)
                let minArea = min(previous.region.width * previous.region.height, item.region.width * item.region.height)
                return !area.isNull && area.width * area.height >= minArea * 0.88
            }
            if !contained { result.append(item) }
            if result.count >= 32 { break }
        }
        return result.sorted { a, b in
            if a.region.minY != b.region.minY { return a.region.minY < b.region.minY }
            return a.region.minX < b.region.minX
        }
    }
}

enum DesktopInspection {
    static let textEdit = "com.apple.TextEdit"
    static let preview = "com.apple.Preview"
    static let supported = [textEdit, preview]

    /// Restrict document re-opening to local, non-executable files handled by
    /// the two system viewers. URLs from web content can never reach here.
    static func eligible(_ path: String, in bundle: String, exists: (String) -> Bool = regularFile) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        let types: Set<String>
        switch bundle {
        case textEdit: types = ["txt", "text", "md", "rtf", "csv", "log"]
        case preview: types = ["pdf", "png", "jpg", "jpeg", "heic", "tif", "tiff", "gif", "bmp"]
        default: return false
        }
        return path.hasPrefix("/") && !path.hasPrefix("//") && WorkspaceSafety.clean(path)
            && types.contains(ext) && exists(path)
    }

    static func regularFile(_ path: String) -> Bool {
        var attributes = stat()
        return lstat(path, &attributes) == 0 && attributes.st_mode & S_IFMT == S_IFREG
            && attributes.st_mode & 0o111 == 0 && FileManager.default.isReadableFile(atPath: path)
    }

    static func path(_ value: String?) -> String? {
        guard let value, let url = URL(string: value), url.isFileURL,
              ["", "localhost"].contains(url.host?.lowercased() ?? ""),
              url.query == nil, url.fragment == nil, url.user == nil, url.password == nil,
              WorkspaceSafety.clean(url.path), url.path.hasPrefix("/") else { return nil }
        return url.standardizedFileURL.path
    }

    static func matching(_ source: WorkspaceSource) -> AXNode? {
        let owner = AXNode.application(pid: source.pid)
        AXUIElementSetMessagingTimeout(owner.element, 0.08)
        let frames = owner.windows.prefix(100).filter { w in
            guard let frame = w.frame else { return false }
            let other = source.frame
            return abs(frame.minX - other.minX) < 4 && abs(frame.minY - other.minY) < 4
                && abs(frame.width - other.width) < 4 && abs(frame.height - other.height) < 4
        }
        return frames.count == 1 ? frames.first : nil
    }

    static func sections(_ root: AXNode, frame: CGRect, terminal: Bool) -> [WorkspaceSection] {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.22
        var visited = 0
        var leaves: [WorkspaceSection] = [], groups: [WorkspaceSection] = []
        func visit(_ node: AXNode, splitChild: Bool, depth: Int) {
            guard visited < 190, depth < 18, !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else { return }
            visited += 1
            let role = node.role
            guard !node.isSecure, ![kAXButtonRole, kAXTextFieldRole, kAXStaticTextRole, "AXToolbar",
                                    kAXMenuBarRole, kAXSplitterRole].contains(role) else { return }
            let kind = WorkspaceSection.Kind.from(role)
            if splitChild || role == kAXScrollAreaRole || kind != nil, let bounds = node.frame,
               let relative = WorkspaceSection.normalize(bounds, inside: frame) {
                if let kind { leaves.append(.init(kind: terminal ? .terminal : kind, region: relative)); return }
                groups.insert(.init(kind: terminal ? .terminal : .group, region: relative), at: 0)
            }
            if role == "AXWebArea" || node.isText { return }
            for child in node.children.prefix(60) { visit(child, splitChild: role == kAXSplitGroupRole, depth: depth + 1) }
        }
        visit(root, splitChild: false, depth: 0)
        return WorkspaceSection.distinct(leaves + groups)
    }

    static func inspect(_ source: WorkspaceSource, window: inout WorkspaceWindow, includeDocuments: Bool, layout: Bool) {
        let isDocument = supported.contains(source.bundle)
        if isDocument && !includeDocuments { window.note = "Saved document capture is off. Enable it in Options to include this file." }
        guard layout || isDocument && includeDocuments,
              SecureFieldMask.shared.verdict(.app(source.pid)) == .mask([]),
              let root = matching(source) else { return }
        if includeDocuments && isDocument, let path = path(root.string(kAXDocumentAttribute)), eligible(path, in: source.bundle) {
            window.kind = .document
            window.page = path
            window.selected = true
            window.note = "Opens the same saved file in a new app instance. Unsaved changes stay in the original."
        }
        if layout {
            let sections = sections(root, frame: source.frame, terminal: source.bundle == WorkspaceScripts.terminal)
            window.sections = sections.isEmpty ? nil : sections
            if window.kind == .terminal, sections.count > 1, window.layouts[window.activeTab] == nil {
                window.note = "Detected \(sections.count) Terminal views. Shared scrollback splits reopen as a single tab."
            }
        }
    }
}

/// A TextEdit or Preview document uses a new app instance. Check the new
/// owner and saved URL before adjusting any window. Never move the original.
@MainActor
enum DesktopDocument {
    static func open(_ path: String, bundle: String, validate: () throws -> Void) async throws -> (NSRunningApplication, AXNode) {
        let error = WorkspaceProblem("Couldn’t identify a new window for this saved document. Check the file and the app.")
        guard DesktopInspection.eligible(path, in: bundle) else { throw error }
        let saved = URL(fileURLWithPath: path).standardizedFileURL
        let name = bundle == DesktopInspection.textEdit ? "TextEdit" : "Preview"
        let app = URL(fileURLWithPath: "/System/Applications/\(name).app")
        guard Bundle(url: app)?.bundleIdentifier == bundle else { throw error }
        let before = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundle).map(\.processIdentifier))
        let options = NSWorkspace.OpenConfiguration()
        options.createsNewApplicationInstance = true
        options.addsToRecentItems = false
        options.promptsUserIfNeeded = false
        try validate()
        let launched = try await NSWorkspace.shared.open([saved], withApplicationAt: app, configuration: options)
        guard !before.contains(launched.processIdentifier), launched.bundleIdentifier == bundle else { throw error }
        let owner = AXNode.application(pid: launched.processIdentifier)
        AXUIElementSetMessagingTimeout(owner.element, 0.15)
        for _ in 0..<40 {
            try validate()
            guard !launched.isTerminated else { throw error }
            let windows = owner.windows.filter { node in
                node.pid == launched.processIdentifier && DesktopInspection.path(node.string(kAXDocumentAttribute)) == saved.path
            }
            if windows.count == 1, let view = windows.first { return (launched, view) }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw error
    }

    static func arrange(_ window: AXNode, app: NSRunningApplication, path: String, frame: CGRect) throws -> Bool {
        var size = frame.size, point = frame.origin
        guard !app.isTerminated, window.pid == app.processIdentifier,
              DesktopInspection.path(window.string(kAXDocumentAttribute)) == path,
              window.isSettable(kAXSizeAttribute), window.isSettable(kAXPositionAttribute),
              let resized = AXValueCreate(.cgSize, &size), let moved = AXValueCreate(.cgPoint, &point),
              window.set(kAXSizeAttribute, resized), window.set(kAXPositionAttribute, moved)
        else { throw WorkspaceProblem("The document opened, but its window couldn’t be placed.") }
        return window.frame == frame
    }
}
