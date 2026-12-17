import Foundation
import Testing
@testable import FreefallApp

struct DesktopInspectionTests {
    @Test func filePathsStayLocal() {
        #expect(DesktopInspection.path("file:///tmp/a%20test.txt") == "/tmp/a test.txt")
        for invalid in [nil, "", "https://example.org/name.pdf", "file://host/tmp/name.txt",
                        "file:///tmp/name.txt?private", "file:///tmp/file.pdf#page", "file:///tmp/%0As.txt", "/tmp/a.txt"] {
            #expect(DesktopInspection.path(invalid) == nil)
        }
        #expect(DesktopInspection.eligible("/tmp/a.txt", in: DesktopInspection.textEdit, exists: { _ in true }))
        #expect(!DesktopInspection.eligible("/tmp/a.txt", in: DesktopInspection.preview, exists: { _ in true }))
        #expect(DesktopInspection.eligible("/tmp/a.PDF", in: DesktopInspection.preview, exists: { _ in true }))
        #expect(!DesktopInspection.eligible("/tmp/sample.command", in: DesktopInspection.textEdit, exists: { _ in true }))
        #expect(!DesktopInspection.eligible("/tmp/sample.txt", in: "another.editor", exists: { _ in true }))
    }

    @Test func plannedDocumentRequiresRegularFileInSupportedApp() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("freefall-doc-test-\(UUID())")
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("list.txt")
        try Data("This file is not read by the workspace scanner.".utf8).write(to: file)
        let link = dir.appendingPathComponent("link.txt")
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        let display = WorkflowRecordingTests.screen
        var doc = WorkspaceWindow(app: "TextEdit", bundle: DesktopInspection.textEdit, kind: .document,
                                  display: display.id, region: CGRect(x: 0, y: 0, width: 1, height: 1), page: file.path)
        func plan() throws -> DesktopReplay {
            try .prepare(WorkspaceSnapshot(name: "Documents", displays: [display], windows: [doc]), on: [display])
        }
        let review = try plan()
        #expect(review.actions.count == 1)
        #expect(review.actions.first?.detail.contains(file.path) == true)
        #expect(review.notices.first?.contains("same file") == true)
        doc.page = link.path
        #expect(throws: WorkspaceProblem.self) { try plan() }
        doc.page = file.path
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        #expect(throws: WorkspaceProblem.self) { try plan() }
        try fm.removeItem(at: file)
        #expect(throws: WorkspaceProblem.self) { try plan() }
    }

    @Test func splitBoundariesReportDistinctContentAreas() throws {
        let frame = CGRect(x: 20, y: 50, width: 1000, height: 800)
        let left = try #require(WorkspaceSection.normalize(CGRect(x: 20, y: 75, width: 200, height: 775), inside: frame))
        let right = try #require(WorkspaceSection.normalize(CGRect(x: 220, y: 75, width: 800, height: 775), inside: frame))
        #expect(left.minX == 0 && right.minX == 0.2)
        let leaves: [WorkspaceSection] = [.init(kind: .editor, region: right), .init(kind: .sidebar, region: left),
                                          .init(kind: .group, region: .init(x: 0, y: 0, width: 1, height: 1))]
        #expect(WorkspaceSection.distinct(leaves).map(\.kind) == [.sidebar, .editor])
        #expect(WorkspaceSection.normalize(.zero, inside: frame) == nil)
    }
}
