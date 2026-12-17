import Foundation
import FreefallCore

/// Saved screen geometry uses the top left of each display's usable desktop.
/// The exact points are retained on an unchanged screen. On a different
/// display the normalized positions preserve the arrangement.
struct WorkspaceDisplay: Identifiable, Equatable, Codable, Sendable {
    var id: String
    var name: String
    var visible: CGRect

    func relative(_ rect: CGRect) -> CGRect {
        CGRect(x: (rect.minX - visible.minX) / max(1, visible.width),
               y: (rect.minY - visible.minY) / max(1, visible.height),
               width: rect.width / max(1, visible.width), height: rect.height / max(1, visible.height))
    }

    func frame(for relative: CGRect) -> CGRect {
        let w = min(visible.width, max(1, (relative.width * visible.width).rounded()))
        let h = min(visible.height, max(1, (relative.height * visible.height).rounded()))
        let x = (relative.minX * visible.width + visible.minX).rounded()
        let y = (relative.minY * visible.height + visible.minY).rounded()
        return CGRect(x: max(visible.minX, min(x, visible.maxX - w)), y: max(visible.minY, min(y, visible.maxY - h)),
                      width: w, height: h)
    }

    static func matching(_ rect: CGRect, in displays: [Self]) -> Self? {
        displays.filter { $0.visible.intersects(rect) }.max { a, b in
            let l = a.visible.intersection(rect), r = b.visible.intersection(rect)
            return l.width * l.height < r.width * r.height
        }
    }
}

enum WorkspaceTool: String, CaseIterable, Codable, Sendable {
    case unknown, shell, codex, claude, gemini, opencode, ollama, custom

    var title: String {
        switch self {
        case .unknown: return "Choose a tool"
        case .shell: return "Shell"
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .gemini: return "Gemini CLI"
        case .opencode: return "OpenCode"
        case .ollama: return "Ollama"
        case .custom: return "Other program"
        }
    }

    /// Only exact executable names or recognisable UI markers are eligible.
    /// Never take a command, arguments or a folder from OCR.
    static func process(_ raw: String) -> Self? {
        let name = (raw as NSString).lastPathComponent.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "- "))
        switch name {
        case "bash", "zsh", "fish", "sh", "tcsh", "nu", "pwsh": return .shell
        case "codex", "codex-aarch64-apple-darwin", "codex-x86_64-apple-darwin": return .codex
        case "claude", "claude-code": return .claude
        case "gemini", "gemini-cli": return .gemini
        case "opencode": return .opencode
        case "ollama": return .ollama
        default: return nil
        }
    }

    static func visualMatch(_ lines: [String]) -> Self? {
        let identities: [(Self, [String])] = [
            (.codex, ["openai codex", "codex cli", "codex (v"]),
            (.claude, ["claude code", "welcome to claude code", "claude code v"]),
            (.gemini, ["gemini cli", "welcome to gemini", "gemini code assist"]),
            (.opencode, ["opencode ", "opencode"]), (.ollama, ["ollama run ", "ollama>"])
        ]
        let matches = identities.filter { _, markers in
            lines.contains { line in
                let s = line.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.symbols).union(.punctuationCharacters))
                return markers.contains { s == $0 || s.hasPrefix($0 + " ") || (($0.hasSuffix(" ") || $0.hasSuffix("(v")) && s.hasPrefix($0)) }
            }
        }
        return matches.count == 1 ? matches[0].0 : nil
    }
}

struct WorkspacePane: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    var tab = 0
    var region = CGRect(x: 0, y: 0, width: 1, height: 1)
    var tool: WorkspaceTool = .unknown
    var directory = ""
    var program = ""
    var arguments = ""
    var evidence: Evidence = .unrecognized
    var active = false

    enum Evidence: String, Codable, Sendable {
        case process = "Running process"
        case pane = "tmux"
        case vision = "Screen match"
        case user = "Edited"
        case unrecognized = "Needs review"
    }

    var executable: String {
        switch tool {
        case .unknown, .shell: return ""
        case .custom: return program
        default: return tool.rawValue
        }
    }

    var command: String {
        guard tool != .unknown else { return "Choose the program to open" }
        guard tool != .shell else { return "Open a shell" }
        return executable + (arguments.isEmpty ? "" : " " + arguments)
    }

    /// A user-entered command is an executable and literal arguments. Shell
    /// interpolation, substitutions and command chaining never occur.
    func argv() throws -> [String] {
        guard tool != .unknown else { throw WorkspaceProblem("Choose a program for each unidentified pane.") }
        if tool == .shell { return [] }
        let name = executable
        guard WorkspaceSafety.clean(name, max: 256), !name.hasPrefix("-"),
              name.range(of: #"^(?:[A-Za-z0-9_.+-]+|/[A-Za-z0-9_./+ -]+)$"#, options: .regularExpression) != nil
        else { throw WorkspaceProblem("Use a program name or an absolute executable path.") }
        return [name] + (try WorkspaceSafety.arguments(arguments))
    }
}

struct WorkspaceWindow: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case terminal, finder, safari, chrome, document, unsupported
    }

    var id = UUID()
    var app: String
    var bundle: String
    var kind: Kind
    var display: String
    var region: CGRect
    var panes: [WorkspacePane] = []
    var page: String = ""
    var tabs: [String] = []
    var activeTab = 0
    var layouts: [Int: String] = [:]
    var terminalTabCount: Int { Set(panes.map(\.tab)).count }
    var selected = true
    var note: String = ""
    var sections: [WorkspaceSection]?
    var hasSkippedTabs: Bool?

    var label: String {
        if kind == .terminal {
            return panes.isEmpty ? app : panes.map { $0.tool.title }.joined(separator: "  ·  ")
        }
        if kind == .safari || kind == .chrome {
            return "\(app) · \(tabs.count) \(tabs.count == 1 ? "tab" : "tabs")"
        }
        return page.isEmpty ? app : "\(app) · " + (page as NSString).lastPathComponent
    }

    var needsReview: Bool {
        kind == .unsupported || (kind == .terminal && (panes.isEmpty || panes.contains {
            $0.tool == .unknown || $0.directory.isEmpty || ($0.tool == .custom && $0.program.isEmpty)
        })) || ((kind == .safari || kind == .chrome) && tabs.isEmpty)
    }

    /// Ignore detection details and random pane ids when sampling a live window.
    func sameContents(as other: Self) -> Bool {
        kind == other.kind && page == other.page && tabs == other.tabs && activeTab == other.activeTab
            && layouts == other.layouts && panes.count == other.panes.count && zip(panes, other.panes).allSatisfy { a, b in
                a.tab == b.tab && a.directory == b.directory && a.tool == b.tool && a.program == b.program && a.arguments == b.arguments
                    && a.region == b.region && a.active == b.active
            }
    }
}

/// A new URL in exactly one selected tab is unambiguous when the two
/// observations include every tab. Never infer navigation from a tab
/// deletion, reorder, change to a background tab or hidden private URL.
struct WorkspaceNavigation: Equatable, Sendable {
    let index: Int
    let count: Int
    let from: String
    let to: String

    init?(before: WorkspaceWindow, after: WorkspaceWindow) {
        let tab = after.activeTab
        guard before.id == after.id, before.kind == after.kind, before.bundle == after.bundle,
              [.chrome, .safari].contains(before.kind),
              before.hasSkippedTabs != true, after.hasSkippedTabs != true,
              before.tabs.count == after.tabs.count, (1...50).contains(after.tabs.count),
              after.tabs.indices.contains(tab), before.tabs[tab] != after.tabs[tab],
              after.tabs.indices.allSatisfy({ $0 == tab || before.tabs[$0] == after.tabs[$0] }),
              WorkspaceSafety.webPage(before.tabs[tab]) == before.tabs[tab],
              WorkspaceSafety.webPage(after.tabs[tab]) == after.tabs[tab] else { return nil }
        index = tab
        count = after.tabs.count
        from = before.tabs[tab]
        to = after.tabs[tab]
    }
}

struct WorkspaceSnapshot: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    var name: String
    var modified = Date()
    var displays: [WorkspaceDisplay]
    var windows: [WorkspaceWindow]
    var selected: [WorkspaceWindow] { windows.filter(\.selected) }
    var panes: Int { selected.reduce(0) { $0 + $1.panes.count } }
}

/// The in-memory observation binds one instance by window number and owner.
/// Neither volatile identifier is used to locate a window on another run.
struct ObservedDesktop: Sendable {
    struct Window: Sendable {
        var key: String
        var value: WorkspaceWindow
    }
    var displays: [WorkspaceDisplay]
    var windows: [Window]
    var front: String?
    func snapshot(name: String) -> WorkspaceSnapshot {
        WorkspaceSnapshot(name: name, displays: displays, windows: windows.map(\.value))
    }
}

struct WorkspaceProblem: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum WorkspaceSafety {
    static func clean(_ text: String, max: Int = 2048, allowEmpty: Bool = false) -> Bool {
        (allowEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) && text.utf8.count <= max
            && !text.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
                    || $0.properties.isBidiControl
            }
    }

    static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func arguments(_ text: String) throws -> [String] {
        guard clean(text, max: 4096, allowEmpty: true) else {
            throw WorkspaceProblem("Arguments must be a single line of at most 4,096 bytes.")
        }
        var words: [String] = [], word = "", quote: Character?
        var started = false, escaped = false
        for c in text {
            if escaped { word.append(c); started = true; escaped = false; continue }
            if c == "\\", quote != "'" { escaped = true; continue }
            if let active = quote {
                if c == active { quote = nil } else { word.append(c) }
            } else if c == "\"" || c == "'" {
                quote = c
                started = true
            } else if c == " " {
                if started { words.append(word); word = ""; started = false }
            } else {
                word.append(c)
                started = true
            }
        }
        guard quote == nil, !escaped else { throw WorkspaceProblem("Close the quote or complete the escape in the arguments.") }
        if started { words.append(word) }
        guard words.count <= 128 else { throw WorkspaceProblem("Use at most 128 arguments per pane.") }
        return words
    }

    /// Local web capture is opt-in. Don't persist URL credentials, fragments,
    /// signed query strings, executable schemes or files from browser tabs.
    static func webPage(_ raw: String) -> String? {
        guard clean(raw, max: 4096), let u = URLComponents(string: raw),
              ["http", "https"].contains(u.scheme?.lowercased() ?? ""),
              u.host?.isEmpty == false, u.user == nil, u.password == nil,
              u.query == nil, u.fragment == nil else { return nil }
        return u.string
    }

    static func hasUsableGeometry(_ rect: CGRect) -> Bool {
        [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height].allSatisfy(\.isFinite)
            && rect.size.width > 0 && rect.size.height > 0 && rect.size.width <= 4 && rect.size.height <= 4
            && rect.maxX > 0 && rect.maxY > 0 && rect.minX < 1 && rect.minY < 1
    }
}
