import AppKit
import Foundation

/// Apple Events are limited to known app identifiers. All user-editable
/// strings pass through a single typed literal boundary. No script source
/// or shell command is accepted from a screen label or accessibility tree.
enum WorkspaceScripts {
    static let terminal = "com.apple.Terminal"
    static let finder = "com.apple.finder"
    static let safari = "com.apple.Safari"
    static let chrome = "com.google.Chrome"
    static let known = [terminal, finder, safari, chrome]

    static let supportsNewTabs: Bool = {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app/Contents/Resources/Terminal.sdef")
        return (try? String(contentsOf: url, encoding: .utf8))?.contains("do script in new tab") == true
    }()

    static func literal(_ text: String) throws -> String {
        guard WorkspaceSafety.clean(text, max: 65536, allowEmpty: true) else {
            throw WorkspaceProblem("A value contains a line break or control character.")
        }
        return "\"" + text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func script(_ bundle: String, _ body: String) throws -> String {
        guard known.contains(bundle) else { throw WorkspaceProblem("This application has no workspace adapter.") }
        return """
        with timeout of 8 seconds
          tell application id "\(bundle)"
            \(body)
          end tell
        end timeout
        """
    }

    static func run(_ source: String) throws -> NSAppleEventDescriptor {
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { throw WorkspaceProblem("The Mac automation script could not load.") }
        let reply = script.executeAndReturnError(&error)
        if let error {
            let code = (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
            if code == -1743 || code == -1744 {
                throw WorkspaceProblem("Allow Freefall to use this app in System Settings → Privacy & Security → Automation.")
            }
            if code == -1712 { throw WorkspaceProblem("The app did not respond. Check what opened before retrying.") }
            // AppleScript error messages may echo commands or sensitive content.
            throw WorkspaceProblem("The Mac app could not complete this step (Apple event \(code)). Check the open windows.")
        }
        return reply
    }

    struct Tab: Equatable {
        var tty: String
        var names: [String]
        var selected: Bool
    }

    struct Window {
        var id: Int
        var bounds: CGRect
        var terminalTabs: [Tab] = []
        var paths: [String] = []
        var selected: Int = 0
        var excluded = 0
    }

    static func windowsSource(bundle: String, visible: [WorkspaceSource] = []) throws -> String {
        // Only ask for contents after a candidate has matched a visible
        // WindowServer id or rectangle. Minimized windows and other Spaces
        // are outside the observation, even for the same app.
        let ids = visible.map { String($0.id) }.joined(separator: ", ")
        let rects = try visible.map { try bounds($0.frame) }.joined(separator: ", ")
        let contents: String
        switch bundle {
        case terminal:
            contents = """
            repeat with t in tabs of w
              set end of entries to {tty of t, processes of t, selected of t}
            end repeat
            """
        case finder:
            contents = "set entries to {POSIX path of (target of w as alias)}"
        case chrome, safari:
            let current = bundle == chrome ? "active tab index of w" : "index of (current tab of w)"
            let guardStart = bundle == chrome ? "if mode of w is \"normal\" then" : ""
            let guardEnd = bundle == chrome ? "end if" : ""
            contents = """
            \(guardStart)
            set selectedIndex to \(current)
            repeat with t in tabs of w
              set end of entries to (URL of t as text)
            end repeat
            \(guardEnd)
            """
        default: throw WorkspaceProblem("This app cannot be read by Apple Events.")
        }
        return try script(bundle, """
        set collectedWindows to {}
        repeat with w in windows
          try
            set windowNumber to id of w
            set windowEdges to (bounds of w as list)
            if windowNumber is in {\(ids)} or windowEdges is in {\(rects)} then
              set entries to {}
              set selectedIndex to 1
              \(contents)
              if (count of entries) > 0 then set end of collectedWindows to {windowNumber as text, windowEdges, entries, selectedIndex}
            end if
          end try
        end repeat
        return collectedWindows
        """)
    }

    static func metadata(_ bundle: String, visible: [WorkspaceSource]) throws -> [Window] {
        guard !visible.isEmpty, !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty else { return [] }
        return decode(try run(windowsSource(bundle: bundle, visible: visible)), bundle: bundle)
    }

    static func decode(_ list: NSAppleEventDescriptor, bundle: String) -> [Window] {
        list.values.compactMap { row -> Window? in
            guard let value = row.atIndex(1)?.stringValue, let id = Int(value), id > 0,
                  let b = row.atIndex(2), let entries = row.atIndex(3) else { return nil }
            let edges = b.values.map { Int($0.int32Value) }
            guard edges.count == 4, edges[2] > edges[0], edges[3] > edges[1] else { return nil }
            var window = Window(id: id, bounds: CGRect(x: edges[0], y: edges[1], width: edges[2] - edges[0], height: edges[3] - edges[1]))
            for (index, entry) in entries.values.enumerated() {
                if bundle == terminal {
                    guard let tty = entry.atIndex(1)?.stringValue else { continue }
                    let isSelected = entry.atIndex(3)?.booleanValue ?? false
                    if isSelected { window.selected = window.terminalTabs.count }
                    let names = entry.atIndex(2)?.values.compactMap(\.stringValue) ?? []
                    window.terminalTabs.append(Tab(tty: tty, names: names, selected: isSelected))
                } else if bundle == finder {
                    if let path = entry.stringValue, path.hasPrefix("/"), WorkspaceSafety.clean(path) { window.paths = [path] }
                } else if let raw = entry.stringValue, let url = WorkspaceSafety.webPage(raw) {
                    if index + 1 == Int(row.atIndex(4)?.int32Value ?? 1) { window.selected = window.paths.count }
                    window.paths.append(url)
                } else {
                    window.excluded += 1
                }
            }
            return window
        }
    }

    static func bounds(_ rect: CGRect) throws -> String {
        let values = [rect.minX, rect.minY, rect.maxX, rect.maxY]
        guard rect.width > 0, rect.height > 0, values.allSatisfy({ $0.isFinite && abs($0) <= 250000 }) else {
            throw WorkspaceProblem("Window bounds are invalid.")
        }
        return "{" + values.map { String(Int($0.rounded())) }.joined(separator: ", ") + "}"
    }

    /// Terminal's do script without an 'in' argument creates a new window.
    /// Find that window by the unique tty the call returned. Never assume
    /// that whichever window happens to be in front is ours.
    static func openTerminal(command: String, rect: CGRect) throws -> String {
        try script(terminal, """
        set oldIDs to id of every window
        set createdTab to do script \(try literal(command))
        set createdTTY to tty of createdTab
        repeat with w in windows
          if (id of w is not in oldIDs) and (tty of selected tab of w is createdTTY) then
            set bounds of w to \(try bounds(rect))
            activate
            return {(id of w) as text, createdTTY}
          end if
        end repeat
        error number -1728
        """)
    }

    static func appendTab(window: Int, tty: String, command: String) throws -> String {
        try script(terminal, """
        set w to window id \(window)
        if \(try literal(tty)) is not in (tty of every tab of w) then error number -1728
        set newTab to do script in new tab \(try literal(command)) next to (last tab of w)
        return tty of newTab
        """)
    }

    static func chooseTab(window: Int, tty: String) throws -> String {
        try script(terminal, """
        set w to window id \(window)
        repeat with t in tabs of w
          if tty of t is \(try literal(tty)) then
            set selected of t to true
            set index of w to 1
            return true
          end if
        end repeat
        error number -1728
        """)
    }

    static func launchInNewShell(window: Int, tty: String, command: String) throws -> String {
        try script(terminal, """
        set w to window id \(window)
        repeat with t in tabs of w
          if tty of t is \(try literal(tty)) then
            if busy of t then error number -1708
            do script \(try literal(command)) in t
            return true
          end if
        end repeat
        error number -1728
        """)
    }

    static func focus(bundle: String, window: Int, tty: String? = nil) throws -> String {
        let check: String
        if bundle == terminal {
            guard let tty else { throw WorkspaceProblem("Missing Terminal window identity.") }
            check = "if \(try literal(tty)) is not in (tty of every tab of w) then error number -1728"
        } else { check = "" }
        return try script(bundle, """
        set w to window id \(window)
        \(check)
        set index of w to 1
        activate
        return (id of w) as text
        """)
    }

    static func move(bundle: String, window: Int, rect: CGRect, tty: String? = nil) throws -> String {
        let check: String
        if bundle == terminal {
            guard let tty else { throw WorkspaceProblem("Missing Terminal window identity.") }
            check = "if \(try literal(tty)) is not in (tty of every tab of w) then error number -1728"
        } else { check = "" }
        return try script(bundle, """
        set w to window id \(window)
        \(check)
        set bounds of w to \(try bounds(rect))
        return (id of w) as text
        """)
    }

    static func openFolder(path: String, rect: CGRect) throws -> String {
        try script(finder, """
        set destinationFolder to POSIX file \(try literal(path)) as alias
        set w to make new Finder window to destinationFolder
        set bounds of w to \(try bounds(rect))
        activate
        return (id of w) as text
        """)
    }

    static func changeFolder(window: Int, path: String) throws -> String {
        try script(finder, """
        set w to Finder window id \(window)
        set target of w to (POSIX file \(try literal(path)) as alias)
        return (id of w) as text
        """)
    }

    /// All navigation is confined to a tab in the fresh window. Reject a
    /// redirect, concurrent edit or changed tab list before replacing a page.
    static func navigate(bundle: String, window: Int, change: WorkspaceNavigation) throws -> String {
        guard [safari, chrome].contains(bundle), window > 0 else {
            throw WorkspaceProblem("No matching browser window is available.")
        }
        let index = change.index + 1
        let check = bundle == chrome ? "if mode of w is not \"normal\" then error number -1728" : ""
        let choose = bundle == chrome ? "set active tab index of w to \(index)" :
            "set current tab of w to tab \(index) of w"
        return try script(bundle, """
        set w to window id \(window)
        \(check)
        if (count of tabs of w) is not \(change.count) then error number -1728
        set t to tab \(index) of w
        considering case
          if (URL of t as text) is not \(try literal(change.from)) then error number -1728
        end considering
        set URL of t to \(try literal(change.to))
        \(choose)
        return (id of w) as text
        """)
    }

    static func updatePages(bundle: String, window: Int, prior: Int, urls: [String], selected: Int) throws -> String {
        guard [safari, chrome].contains(bundle), prior > 0, (0..<(prior + urls.count)).contains(selected),
              prior + urls.count <= 50, urls.allSatisfy({ WorkspaceSafety.webPage($0) == $0 }) else {
            throw WorkspaceProblem("The browser tabs have changed. Review this step.")
        }
        let append = try urls.map {
            "make new tab at end of tabs of w with properties {URL:\(try literal($0))}"
        }.joined(separator: "\n")
        let choose = bundle == chrome ? "set active tab index of w to \(selected + 1)" :
            "set current tab of w to tab \(selected + 1) of w"
        return try script(bundle, """
        set w to window id \(window)
        if (count of tabs of w) is not \(prior) then error number -1728
        \(append)
        \(choose)
        return (id of w) as text
        """)
    }

    static func openPages(bundle: String, urls: [String], selected: Int, rect: CGRect) throws -> String {
        guard bundle == chrome || bundle == safari, urls.indices.contains(selected), urls.count <= 50,
              urls.allSatisfy({ WorkspaceSafety.webPage($0) == $0 }) else {
            throw WorkspaceProblem("Review the web pages before opening a new browser window.")
        }
        let first = try literal(urls[0])
        let rest = try urls.dropFirst().map {
            "make new tab at end of tabs of w with properties {URL:\(try literal($0))}"
        }.joined(separator: "\n")
        let create = bundle == chrome ? """
            set w to make new window
            set URL of active tab of w to \(first)
            """ : """
            set oldIDs to id of every window
            make new document with properties {URL:\(first)}
            set w to first window whose id is not in oldIDs
            """
        let choose = bundle == chrome ? "set active tab index of w to \(selected + 1)" :
            "set current tab of w to tab \(selected + 1) of w"
        return try script(bundle, """
        \(create)
        \(rest)
        \(choose)
        set bounds of w to \(try bounds(rect))
        activate
        return (id of w) as text
        """)
    }
}

extension NSAppleEventDescriptor {
    var values: [NSAppleEventDescriptor] {
        let count = numberOfItems
        guard count > 0 && count < 4096 else { return [] }
        return (1...count).compactMap { atIndex($0) }
    }
}
