import Darwin
import Foundation
import FreefallCore

/// Local only. The library is separate from task memory, task history and
/// settings, and nothing reads it before one of the two library views opens.
struct DesktopLibrary {
    struct Contents: Codable, Equatable {
        var version = 1
        var revision: UUID?
        var workspaces: [WorkspaceSnapshot] = []
        var workflows: [RecordedWorkflow] = []

        func validated() throws -> Self {
            let error = WorkspaceProblem("The saved library is invalid or too large. The existing file is unchanged.")
            func unique<T: Identifiable>(_ values: [T]) -> Bool { Set(values.map(\.id)).count == values.count }
            func window(_ w: WorkspaceWindow) -> Bool {
                (w.sections?.count ?? 0) <= 32 && (w.sections ?? []).allSatisfy { WorkspaceSafety.hasUsableGeometry($0.region) }
                    && w.panes.count <= 300 && unique(w.panes) && w.tabs.count <= 50 && w.layouts.count <= 50
                    && w.panes.allSatisfy { (0..<50).contains($0.tab) && WorkspaceSafety.hasUsableGeometry($0.region) }
                    && (0..<50).contains(w.activeTab) && WorkspaceSafety.hasUsableGeometry(w.region)
                    && WorkspaceSafety.clean(w.app, max: 200) && WorkspaceSafety.clean(w.bundle, max: 240)
            }
            func valid(_ name: String, _ displays: [WorkspaceDisplay]) -> Bool {
                WorkspaceSafety.clean(name, max: 160) && displays.count <= 32 && unique(displays)
                    && displays.allSatisfy { d in
                        d.visible.width > 0 && d.visible.height > 0 && (try? WorkspaceScripts.bounds(d.visible)) != nil
                    }
            }
            guard version == 1, workspaces.count <= 200, workflows.count <= 200, unique(workspaces), unique(workflows),
                  workspaces.allSatisfy({ w in
                      valid(w.name, w.displays) && (1...100).contains(w.windows.count) && unique(w.windows)
                          && w.windows.allSatisfy(window)
                  }),
                  workflows.allSatisfy({ flow in
                      valid(flow.name, flow.displays) && (1...WorkflowRecording.limit).contains(flow.steps.count)
                          && unique(flow.steps) && flow.steps.allSatisfy { step in
                              (step.window.map(window) ?? true) && step.seconds.isFinite && (0...600).contains(step.seconds)
                                  && (step.recordedPause.map { $0.isFinite && (1...600).contains($0) } ?? true)
                          }
                  }) else { throw error }
            return self
        }

        mutating func add(_ snapshot: WorkspaceSnapshot, now: Date = Date()) throws {
            var item = snapshot
            // Unchecked windows, including their folders, are never saved.
            item.windows = item.selected.filter { $0.kind != .unsupported }
            guard !item.windows.isEmpty else { throw WorkspaceProblem("Select a window before saving.") }
            item.modified = now
            item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            workspaces.removeAll { $0.id == item.id }
            workspaces.insert(item, at: 0)
        }

        mutating func add(_ workflow: RecordedWorkflow, now: Date = Date()) throws {
            var item = workflow
            guard !item.steps.isEmpty else { throw WorkspaceProblem("Record or add a step before saving.") }
            item.modified = now
            item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            workflows.removeAll { $0.id == item.id }
            workflows.insert(item, at: 0)
        }
    }

    var directory = MemoryStore.defaultDirectory
    private let filename = "desktop.json"
    private let limit = 8 * 1024 * 1024
    private var file: URL { directory.appendingPathComponent(filename) }
    private var problem: WorkspaceProblem {
        WorkspaceProblem("Can’t use the local desktop library. Check ownership and permissions for \(file.path).")
    }

    func load() throws -> Contents {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return Contents() }
        guard fd >= 0 else { throw problem }
        defer { close(fd) }
        try checkDirectory(fd)
        return try readFile(in: fd)
    }

    private func checkDirectory(_ fd: Int32) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0 else { throw problem }
    }

    private func readFile(in folder: Int32) throws -> Contents {
        let fd = openat(folder, filename, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return Contents() }
        guard fd >= 0 else { throw problem }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_size <= limit else { throw problem }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try handle.read(upToCount: limit + 1), data.count == info.st_size, data.count <= limit,
              let contents = try? JSONDecoder().decode(Contents.self, from: data), contents.revision != nil else {
            throw WorkspaceProblem("Couldn’t read \(file.path). The original file was left in place.")
        }
        return try contents.validated()
    }

    @discardableResult func save(_ contents: Contents) throws -> Contents {
        var next = try contents.validated()
        next.revision = UUID()
        let data = try JSONEncoder().encode(next)
        guard data.count <= limit else { throw WorkspaceProblem("The local library reached 8 MB. Remove unused items first.") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw problem }
        defer { close(folder) }
        try checkDirectory(folder)
        guard flock(folder, LOCK_EX | LOCK_NB) == 0 else { throw WorkspaceProblem("The library is being saved elsewhere. Try again.") }
        guard try readFile(in: folder).revision == contents.revision else {
            throw WorkspaceProblem("The library changed in another window. Reload before saving.")
        }
        let temp = ".desktop-\(UUID()).tmp"
        let fd = openat(folder, temp, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw problem }
        defer { close(fd); unlinkat(folder, temp, 0) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        try handle.write(contentsOf: data)
        guard fsync(fd) == 0, renameat(folder, temp, folder, filename) == 0 else { throw problem }
        return next
    }
}
