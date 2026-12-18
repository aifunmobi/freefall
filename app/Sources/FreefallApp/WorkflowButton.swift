import AppKit
import FreefallClient

/// Optional. A user can name one other app whose native button clicks to
/// observe. Neither mouse coordinates nor any key events go into the file.
/// Playback requires a single matching accessible, enabled button.
struct WorkflowButton: Equatable, Codable, Sendable {
    var app: String
    var bundle: String
    var identifier: String
    var name: String

    static func allowedApp(_ bundle: String) -> Bool {
        let normalized = bundle.lowercased()
        guard WorkspaceSafety.clean(bundle, max: 180), bundle != Bundle.main.bundleIdentifier, bundle.contains("."),
              !WorkspaceScripts.known.contains(bundle) else { return false }
        return !["password", "keychain", "systempreferences", "systemsettings", "securityagent",
                 "authentication", "loginwindow", "systemuiserver", "freefall"].contains { normalized.contains($0) }
    }

    var eligible: Bool {
        guard Self.allowedApp(bundle), WorkspaceSafety.clean(app, max: 160), WorkspaceSafety.clean(name, max: 100),
              WorkspaceSafety.clean(identifier, max: 160), !identifier.contains("@"), !name.contains("@"),
              !identifier.contains("://"), !name.contains("://") else { return false }
        let fields = [name, identifier].map {
            $0.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                       locale: Locale(identifier: "en_US_POSIX"))
        }
        // Check each field independently. A native identifier often uses
        // camel case or separators while the visible label is localized.
        for field in fields {
            let words = field.split { !$0.isLetter && !$0.isNumber }
            guard !words.isEmpty, !words.contains("ok"), !words.contains("yes") else { return false }
            let compact = words.joined()
            if ["signin", "signout", "login", "logout", "delete", "transfer", "purchase", "authorize",
                "loschen", "bezahlen", "uberweisen", "senden", "bestatigen", "supprimer", "envoyer",
                "eliminar", "enviar", "borrar", "pagar"].contains(where: { compact.contains($0) }) { return false }
        }
        let label = fields.joined(separator: " ")
        // User-facing safety net for common irreversible and sensitive actions.
        // This isn't a classifier. The exact app and name are reviewed as well.
        return !["delete", "remove", "erase", "trash", "buy", "purchase", "pay", "transfer", "send", "publish",
                 "post", "share", "submit", "accept", "approve", "grant", "confirm", "unlock", "allow", "install",
                 "run", "execute", "close", "save", "password", "credential", "log in", "sign in", "sign out",
                 "authorize", "continue", "token", "cancel", "quit"].contains { label.contains($0) }
    }

    /// Do not cross a text field, password field or web surface to find a
    /// clickable ancestor. Ignore window controls and arbitrary page links.
    static func inspect(at point: CGPoint, target: WorkspaceScope.Target) -> WorkflowButton? {
        guard allowedApp(target.bundle), let app = NSRunningApplication(processIdentifier: target.pid),
              app.bundleIdentifier == target.bundle, let appName = app.localizedName,
              SecureFieldMask.shared.verdict(.app(target.pid)) == .mask([]) else { return nil }
        let root = AXNode.application(pid: target.pid)
        AXUIElementSetMessagingTimeout(root.element, 0.12)
        guard var node = root.element(at: point), node.pid == target.pid else { return nil }
        for _ in 0..<5 {
            guard !node.isSecure, !node.isText, node.role != "AXWebArea" else { return nil }
            if node.role == kAXButtonRole, node.enabled, node.actions.contains(kAXPressAction) {
                let label = node.title.isEmpty ? node.label : node.title
                let result = WorkflowButton(app: appName, bundle: target.bundle, identifier: node.identifier, name: label)
                guard result.eligible, validHierarchy(node) else { return nil }
                return result
            }
            guard let parent = node.parent else { break }
            node = parent
        }
        return nil
    }

    static func validHierarchy(_ button: AXNode) -> Bool {
        var node = button
        for _ in 0..<30 {
            if node.isSecure || node.isText || node.role == "AXWebArea" || node.role == "AXSheet" || node.role == "AXDialog" {
                return false
            }
            if node.role == kAXWindowRole { return node.subrole == kAXStandardWindowSubrole }
            guard let parent = node.parent else { return false }
            node = parent
        }
        return false
    }

    func resolve(pid: pid_t) throws -> AXNode {
        let error = WorkspaceProblem("Couldn’t find a unique “\(name)” button in \(app). No click was sent.")
        guard eligible, NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundle,
              SecureFieldMask.shared.verdict(.app(pid)) == .mask([]) else { throw error }
        let root = AXNode.application(pid: pid)
        AXUIElementSetMessagingTimeout(root.element, 0.12)
        let until = ProcessInfo.processInfo.systemUptime + 2
        var queue = root.windows
        var match: AXNode?
        var visited = 0
        while let node = queue.popLast() {
            visited += 1
            guard visited <= 1600, ProcessInfo.processInfo.systemUptime < until else { throw error }
            if node.isSecure || node.isText || node.role == "AXWebArea" { continue }
            if node.role == kAXButtonRole, node.identifier == identifier,
               (node.title.isEmpty ? node.label : node.title) == name, node.pid == pid,
               node.enabled, node.actions.contains(kAXPressAction), Self.validHierarchy(node) {
                guard match == nil else { throw error }
                match = node
            }
            queue.append(contentsOf: node.children)
        }
        guard let match else { throw error }
        return match
    }
}
