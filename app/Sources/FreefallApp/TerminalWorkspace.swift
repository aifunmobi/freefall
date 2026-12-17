import AppKit
import Foundation
import FreefallCore

/// Local, bounded metadata reads. No process arguments, shell history,
/// clipboard, environment dumps, terminal text buffers or network requests.
enum WorkspaceProcess {
    struct Result { let ok: Bool; let output: String }

    static func run(_ executable: String, _ arguments: [String], timeout: Double = 3,
                    environment: [String: String]? = nil) -> Result {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        if let environment { p.environment = environment }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return Result(ok: false, output: "") }
        let deadline = ProcessInfo.processInfo.systemUptime + min(12, max(0.05, timeout))
        let handle = pipe.fileHandleForReading
        defer { try? handle.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 32768)
        // A child or a descendant can leave the pipe open. Never wait for
        // EOF unconditionally, and don't block the UI while stopping a scan.
        var eof = false
        while !eof || p.isRunning {
            guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else {
                if p.isRunning { p.terminate() }
                return Result(ok: false, output: "")
            }
            if eof { Thread.sleep(forTimeInterval: 0.001); continue }
            var fd = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&fd, 1, 60)
            if ready == 0 || ready < 0 && errno == EINTR { continue }
            guard ready > 0 else {
                if p.isRunning { p.terminate() }
                return Result(ok: false, output: "")
            }
            let count = Darwin.read(fd.fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0, data.count + count <= 1_048_576 else {
                if p.isRunning { p.terminate() }
                return Result(ok: false, output: "")
            }
            if count == 0 { eof = true }
            else { data.append(contentsOf: buffer.prefix(count)) }
        }
        return Result(ok: p.terminationStatus == 0, output: String(decoding: data, as: UTF8.self))
    }

    /// Resolve the reviewed executable before changing directory. The
    /// Terminal shell's aliases or a relative PATH entry in a project
    /// cannot shadow the program the user approved.
    static func executable(_ name: String) -> String? {
        guard WorkspaceSafety.clean(name, max: 512) else { return nil }
        if name.hasPrefix("/") { return ChatGPTPlan.trustedExecutable(name) ? name : nil }
        guard !name.contains("/") && !name.hasPrefix("-") else { return nil }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let nvm = home + "/.nvm/versions/node"
        let bins = ((try? fm.contentsOfDirectory(atPath: nvm)) ?? []).prefix(100).map { nvm + "/" + $0 + "/bin" }
        let dirs = ChatGPTPlan.candidateDirectories(home: home, nvmBins: bins) + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
            + ChatGPTPlan.pathDirectories(ProcessInfo.processInfo.environment["PATH"], cwd: fm.currentDirectoryPath)
        var seen: Set<String> = []
        for dir in dirs where seen.insert(dir).inserted {
            let path = (dir as NSString).appendingPathComponent(name)
            if WorkspaceSafety.clean(path), ChatGPTPlan.trustedExecutable(path) { return path }
        }
        return nil
    }

    /// Versioned executables (for example a symlink named "claude") can
    /// report only a version in ps. Compare the executable file, never argv.
    static func versionedTool(_ process: String) -> WorkspaceTool? {
        guard let pid = Int32(process), pid > 0 else { return nil }
        var bytes = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &bytes, 4096) > 0 else { return nil }
        let path = String(cString: bytes)
        if let tool = WorkspaceTool.process(path) { return tool }
        let name = (path as NSString).lastPathComponent
        guard name.first?.isNumber == true else { return nil }
        return [WorkspaceTool.claude, .codex, .gemini, .opencode, .ollama].first { tool in
            guard let candidate = executable(tool.rawValue) else { return false }
            return (candidate as NSString).resolvingSymlinksInPath == path
        }
    }

    static var tmux: String? {
        ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/opt/local/bin/tmux", "/usr/bin/tmux"]
            .first(where: { ChatGPTPlan.trustedExecutable($0) })
    }

    /// Only look at processes attached to this Terminal tab's tty. A login
    /// shell can be waiting for a child. Prefer the foreground process group.
    static func tab(tty: String, names: [String], directoryHint: String = "") -> WorkspacePane {
        guard WorkspaceSafety.clean(tty, max: 24), tty.range(of: #"^/dev/tty[a-zA-Z0-9]{1,16}$"#, options: .regularExpression) != nil else {
            return WorkspacePane(directory: directoryHint)
        }
        let rows = run("/bin/ps", ["-t", String(tty.dropFirst(5)), "-o", "pid=,pgid=,tpgid=,ucomm="]).output
        var foreground: [(String, String)] = [], attached: [(String, String)] = []
        for line in rows.split(separator: "\n") {
            let cols = line.split(maxSplits: 3, whereSeparator: \.isWhitespace).map(String.init)
            guard cols.count == 4, let pid = Int32(cols[0]), pid > 0 else { continue }
            let row = (cols[0], cols[3].trimmingCharacters(in: .whitespaces))
            attached.append(row)
            if cols[1] == cols[2] { foreground.append(row) }
        }
        let candidates = foreground.isEmpty ? attached : foreground
        var tool = identify(names: candidates.map(\.1))
        if tool == .unknown || candidates.isEmpty {
            let alternative = identify(names: names)
            if alternative != .shell || candidates.isEmpty { tool = alternative }
        }
        let preferred = candidates.last { WorkspaceTool.process($0.1) == tool } ?? candidates.last
        var directory = directoryHint
        if let pid = preferred?.0 {
            if tool == .unknown, let identified = versionedTool(pid) { tool = identified }
            let info = run("/usr/sbin/lsof", ["-nP", "-a", "-p", pid, "-d", "cwd", "-Fn"]).output
            if let path = info.split(separator: "\n").first(where: { $0.hasPrefix("n/") }).map({ String($0.dropFirst()) }),
               WorkspaceSafety.clean(path) { directory = path }
        }
        return WorkspacePane(tool: tool, directory: directory,
                             evidence: tool == .unknown ? .unrecognized : .process, active: true)
    }

    static func identify(names: [String]) -> WorkspaceTool {
        let processes = names.compactMap(WorkspaceTool.process)
        if let tool = processes.last(where: { $0 != .shell }) { return tool }
        let last = names.last(where: { !["login", "tlogin", "loginwindow"].contains($0) })
        return last.flatMap(WorkspaceTool.process) ?? .unknown
    }
}

struct TerminalMultiplexer {
    var executable: String
    /// Injected only for an isolated integration-test server.
    var socket: String?
    var environment: [String: String]?

    func read(_ command: [String]) -> WorkspaceProcess.Result {
        WorkspaceProcess.run(executable, (socket.map { ["-L", $0] } ?? []) + ["-u", "-N"] + command, environment: environment)
    }

    struct Layout {
        var raw: String
        var panes: [WorkspacePane]
    }

    /// Query the window actually displayed by this client. A tmux setup can
    /// have several sessions and inactive windows which must not be copied.
    func visibleLayouts(only ttys: Set<String>) -> [String: Layout] {
        guard !ttys.isEmpty else { return [:] }
        let clients = read(["list-clients", "-F", "#{client_tty}|#{window_id}|#{window_width}x#{window_height}"])
        guard clients.ok else { return [:] }
        var matches: [String: Layout] = [:]
        for row in clients.output.split(separator: "\n") {
            let cols = row.split(separator: "|", maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
            guard cols.count == 3, ttys.contains(cols[0]), cols[1].range(of: #"^@[0-9]+$"#, options: .regularExpression) != nil,
                  let layout = inspect(window: cols[1], raw: cols[2]) else { continue }
            matches[cols[0]] = layout
        }
        return matches
    }

    func inspect(window: String, raw: String) -> Layout? {
        guard let size = Self.dimensions(raw) else { return nil }
        let format = "#{pane_left}|#{pane_top}|#{pane_width}|#{pane_height}|#{pane_active}|#{pane_current_command}|#{pane_current_path}"
        let result = read(["list-panes", "-t", window, "-F", format])
        guard result.ok else { return nil }
        var panes: [WorkspacePane] = []
        for row in result.output.split(separator: "\n") {
            let f = row.split(separator: "|", maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
            guard f.count == 7, let x = Double(f[0]), let y = Double(f[1]), let w = Double(f[2]), let h = Double(f[3]),
                  x >= 0, y >= 0, w > 0, h > 0, x + w <= size.x, y + h <= size.y,
                  WorkspaceSafety.clean(f[6]), f[6].hasPrefix("/") else { return nil }
            let region = CGRect(x: x / size.x, y: y / size.y, width: w / size.x, height: h / size.y)
            let tool = WorkspaceTool.process(f[5]) ?? .unknown
            panes.append(WorkspacePane(region: region, tool: tool, directory: f[6],
                                       evidence: tool == .unknown ? .unrecognized : .pane, active: f[4] == "1"))
        }
        guard !panes.isEmpty, panes.count <= 32 else { return nil }
        return Layout(raw: raw, panes: panes)
    }

    /// Use the stable cell measurements rather than storing the opaque
    /// window_layout value (a string on older tmux, JSON on 3.8).
    static func dimensions(_ raw: String) -> CGPoint? {
        let parts = raw.components(separatedBy: "x")
        guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]),
              (2...2000).contains(w), (2...1200).contains(h), raw == "\(w)x\(h)" else { return nil }
        return CGPoint(x: w, y: h)
    }
}

/// Recursively find the one-cell dividers in a measured tmux window. The
/// reconstruction is independent of other sessions, pane ids and tmux's
/// layout encoding. A missing pane or a non-tiling layout is a hard stop.
indirect enum TerminalSplit {
    case leaf(Int)
    case cut(horizontal: Bool, extent: Int, first: TerminalSplit, second: TerminalSplit)

    var firstIndex: Int {
        switch self {
        case .leaf(let i): return i
        case .cut(_, _, let a, _): return a.firstIndex
        }
    }

    var order: [Int] {
        switch self {
        case .leaf(let i): return [i]
        case .cut(_, _, let a, let b): return a.order + b.order
        }
    }

    static func read(_ panes: [WorkspacePane], width: Int, height: Int) throws -> Self {
        let problem = WorkspaceProblem("The panes do not form a complete layout. Capture the window again.")
        let root = CGRect(x: 0, y: 0, width: width, height: height)
        let cells = try panes.map { pane -> CGRect in
            let r = pane.region
            guard WorkspaceSafety.hasUsableGeometry(r) else { throw problem }
            let result = CGRect(x: (r.origin.x * root.width).rounded(), y: (r.origin.y * root.height).rounded(),
                                width: (r.width * root.width).rounded(), height: (r.height * root.height).rounded())
            guard result.width >= 1, result.height >= 1, root.contains(result) else { throw problem }
            return result
        }
        func build(_ group: [Int], _ area: CGRect) throws -> Self {
            if let only = group.first, group.count == 1, cells[only] == area { return .leaf(only) }
            for horizontal in [true, false] {
                func start(_ r: CGRect) -> CGFloat { horizontal ? r.minX : r.minY }
                func end(_ r: CGRect) -> CGFloat { horizontal ? r.maxX : r.maxY }
                for cut in Set(group.map { start(cells[$0]) }).sorted() where cut > start(area) + 1 {
                    let left = group.filter { end(cells[$0]) <= cut - 1 }
                    let right = group.filter { start(cells[$0]) >= cut }
                    guard !left.isEmpty, !right.isEmpty, left.count + right.count == group.count else { continue }
                    var a = area, b = area
                    if horizontal {
                        a.size.width = cut - 1 - area.minX
                        b.origin.x = cut
                        b.size.width = area.maxX - cut
                    } else {
                        a.size.height = cut - 1 - area.minY
                        b.origin.y = cut
                        b.size.height = area.maxY - cut
                    }
                    return try .cut(horizontal: horizontal, extent: Int(end(area) - cut),
                                    first: build(left, a), second: build(right, b))
                }
            }
            throw problem
        }
        return try build(Array(panes.indices), root)
    }
}

/// This plan contains only reviewed, literal user arguments and known app
/// launches. tmux always gets a fresh, randomly named server for each copy.
struct TerminalLaunch: Equatable, Sendable {
    var command: String
    var socket: String?
    var details: [String]
    var detachedArguments: [String] = []
    var programs: [String] = []
    var folders: [String] = []

    static func make(panes: [WorkspacePane], layout: String?, tmux: String? = WorkspaceProcess.tmux,
                     resolve: (String) -> String? = { $0 },
                     validateFolder: (String) -> Bool = WorkspaceSafety.folderExists) throws -> Self {
        guard (1...32).contains(panes.count) else { throw WorkspaceProblem("Choose between 1 and 32 panes per tab.") }
        let quote = WorkspaceSafety.shellQuote
        var commands: [String] = [], details: [String] = [], programs: [String] = []
        for pane in panes {
            let path = pane.directory
            guard WorkspaceSafety.clean(path), path.hasPrefix("/"), validateFolder(path) else {
                throw WorkspaceProblem("Choose an existing folder for every pane.")
            }
            var words = try pane.argv()
            if let name = words.first {
                let located = resolve(name) ?? name
                guard WorkspaceSafety.clean(located) else { throw WorkspaceProblem("The program path is invalid.") }
                words[0] = located
                programs.append(located)
            }
            let command = words.map(quote).joined(separator: " ")
            commands.append(command)
            details.append("cd -- " + quote(path) + (command.isEmpty ? "" : " && " + command))
        }
        if layout == nil, panes.count == 1 { return Self(command: details[0], details: details, programs: programs, folders: panes.map(\.directory)) }
        guard let tmux else { throw WorkspaceProblem("Install tmux to reproduce this split layout.") }
        guard let layout, let dimensions = TerminalMultiplexer.dimensions(layout) else {
            throw WorkspaceProblem("This split layout is incomplete. Capture it again before running.")
        }
        let socket = "freefall-" + UUID().uuidString.lowercased()
        let prefix = [tmux, "-u", "-L", socket, "-f", "/dev/null"]
        let w = String(Int(dimensions.x)), h = String(Int(dimensions.y))
        let tree = try TerminalSplit.read(panes, width: Int(dimensions.x), height: Int(dimensions.y))
        func start(_ n: Int) -> [String] {
            let path = panes[n].directory.replacingOccurrences(of: "#", with: "##")
            // A final semicolon is tmux's command boundary even when the
            // enclosing shell quoted it. Directory syntax disambiguates it.
            let folder = path.hasSuffix(";") ? path + "/" : path
            return ["-c", folder] + (commands[n].isEmpty ? [] : ["exec " + commands[n]])
        }
        var steps = [["new-session", "-d", "-s", "copy", "-x", w, "-y", h] + start(tree.firstIndex)]
        func split(_ node: TerminalSplit, index: Int) {
            guard case .cut(let horizontal, let extent, let a, let b) = node else { return }
            steps.append(["split-window", "-d", horizontal ? "-h" : "-v", "-l", String(extent),
                          "-t", "copy:0.\(index)"] + start(b.firstIndex))
            // Finish the right child first. Splitting the left one changes
            // the pane indices to its right.
            split(b, index: index + 1)
            split(a, index: index)
        }
        split(tree, index: 0)
        let active = tree.order.firstIndex { panes[$0].active } ?? 0
        steps.append(["select-pane", "-t", "copy:0.\(active)"])
        let detached = prefix + steps.enumerated().flatMap { i, step in (i == 0 ? [] : [";"]) + step }
        let args = detached + [";", "attach-session", "-t", "copy"]
        return Self(command: args.map(quote).joined(separator: " "), socket: socket,
                    details: details, detachedArguments: detached, programs: [tmux] + programs, folders: panes.map(\.directory))
    }
}

extension WorkspaceSafety {
    static func folderExists(_ path: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue
    }
}

/// A copy runs on an isolated socket. Remember only the sockets we created
/// on this launch and check their actual client tty before using the layout.
/// Never enumerate all sockets or inspect unrelated sessions.
final class WorkspaceSockets: @unchecked Sendable {
    static let shared = WorkspaceSockets()
    private let lock = NSLock()
    private var byTTY: [String: String] = [:]

    func remember(_ launch: TerminalLaunch, tty: String) {
        guard let socket = launch.socket, socket.hasPrefix("freefall-"), UUID(uuidString: String(socket.dropFirst(9))) != nil else { return }
        lock.withLock {
            if byTTY.count >= 256, let key = byTTY.keys.first { byTTY[key] = nil }
            byTTY[tty] = socket
        }
    }

    func visible(executable: String, ttys: Set<String>) -> [String: TerminalMultiplexer.Layout] {
        guard !ttys.isEmpty else { return [:] }
        var layouts = TerminalMultiplexer(executable: executable).visibleLayouts(only: ttys)
        let sockets = lock.withLock { byTTY.filter { ttys.contains($0.key) } }
        for (tty, socket) in sockets where layouts[tty] == nil {
            guard !Task.isCancelled else { break }
            let mux = TerminalMultiplexer(executable: executable, socket: socket)
            if let layout = mux.visibleLayouts(only: [tty])[tty] { layouts[tty] = layout }
        }
        return layouts
    }
}
