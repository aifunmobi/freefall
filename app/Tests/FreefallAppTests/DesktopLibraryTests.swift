import Foundation
import Testing
@testable import FreefallApp

struct DesktopLibraryTests {
    private func usingLibrary(_ block: (DesktopLibrary, URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("freefall-library-tests-\(UUID())")
        let dir = root.appendingPathComponent("library")
        defer { try? FileManager.default.removeItem(at: root) }
        try block(DesktopLibrary(directory: dir), dir, dir.appendingPathComponent("desktop.json"))
    }

    @Test func independentLibrariesOmitUncheckedWindowsAndSurviveRestart() throws {
        try usingLibrary { library, dir, file in
            var contents = try library.load()
            #expect(!FileManager.default.fileExists(atPath: dir.path))
            let workflow = RecordedWorkflow.example(display: WorkflowRecordingTests.screen, folder: "/tmp")
            var snapshot = workflow.arrangement
            snapshot.windows[0].selected = false
            snapshot.windows[0].panes[0].directory = "/sensitive/unchecked"
            try contents.add(snapshot)
            try contents.add(workflow)
            let saved = try library.save(contents)
            let fm = FileManager.default
            let folderMode = try fm.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
            let fileMode = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            #expect(folderMode == 0o700 && fileMode == 0o600)
            var reopened = try DesktopLibrary(directory: dir).load()
            #expect(reopened == saved)
            #expect(reopened.workspaces.first?.windows.count == 2)
            #expect(!String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("sensitive"))
            #expect(reopened.workflows.first?.steps.count == 6)
            var renamed = workflow
            renamed.name = "New name"
            try reopened.add(renamed)
            #expect(reopened.workflows.count == 1)
            reopened.workspaces.removeAll()
            let last = try library.save(reopened)
            #expect(try library.load().workspaces.isEmpty)
            #expect(try library.load().workflows.first?.name == "New name")
            #expect(throws: WorkspaceProblem.self) { try library.save(saved) }
            #expect(try library.load() == last)
            #expect(try fm.contentsOfDirectory(atPath: dir.path) == ["desktop.json"])
        }
    }

    @Test func damagedOrLinkedLibraryCannotBeOverwritten() throws {
        try usingLibrary { library, dir, file in
            let fm = FileManager.default
            let other = dir.deletingLastPathComponent().appendingPathComponent("personal.txt")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data("unchanged".utf8).write(to: other)
            try fm.createSymbolicLink(at: file, withDestinationURL: other)
            #expect(throws: WorkspaceProblem.self) { try library.load() }
            #expect(throws: WorkspaceProblem.self) { try library.save(.init()) }
            try fm.removeItem(at: file)
            try fm.linkItem(at: other, to: file)
            #expect(throws: WorkspaceProblem.self) { try library.save(.init()) }
            #expect(try Data(contentsOf: other) == Data("unchanged".utf8))
            try fm.removeItem(at: file)
            try Data("{".utf8).write(to: file)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            #expect(throws: WorkspaceProblem.self) { try library.save(.init()) }
            #expect(try Data(contentsOf: file) == Data("{".utf8))
            try fm.removeItem(at: file)
            let saved = try library.save(.init())
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
            #expect(throws: WorkspaceProblem.self) { try library.load() }
            #expect(throws: WorkspaceProblem.self) { try library.save(saved) }
        }
    }

    @Test func invalidNumbersAndDuplicateIDsCannotReachTheEditor() throws {
        var workflow = RecordedWorkflow.example(display: WorkflowRecordingTests.screen, folder: "/tmp")
        var contents = DesktopLibrary.Contents()
        workflow.steps.append(workflow.steps[0])
        try contents.add(workflow)
        #expect(throws: WorkspaceProblem.self) { try contents.validated() }
        workflow.steps.removeLast()
        workflow.steps[0].window?.activeTab = Int.max
        try contents.add(workflow)
        #expect(throws: WorkspaceProblem.self) { try contents.validated() }
        workflow.steps[0].window?.activeTab = 0
        workflow.steps[0].window?.region.size.width = .infinity
        try contents.add(workflow)
        #expect(throws: WorkspaceProblem.self) { try contents.validated() }
    }
}
