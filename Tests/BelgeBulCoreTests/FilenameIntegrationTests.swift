import Foundation
import XCTest
@testable import BelgeBulCore

final class FilenameIntegrationTests: XCTestCase {
    var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func write(_ url: URL, _ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    private func archive(_ target: URL, _ entries: [String: String]) throws {
        let staging = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        for (path, text) in entries { try write(staging.appendingPathComponent(path), text) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = staging
        process.arguments = ["-q", "-r", target.path, "."]
        try process.run(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testRealOfficeFilenameHitsAndCompletePreview() async throws {
        let docs = root.appendingPathComponent("docs")
        let longText = "STARTMARKER " + String(repeating: "Türkçe norsk English metin ", count: 900) + " ENDMARKER"
        let docx = docs.appendingPathComponent("2025.docx")
        let odt = docs.appendingPathComponent("2025.odt")
        try archive(docx, ["word/document.xml": "<w:document xmlns:w='http://schemas.openxmlformats.org/wordprocessingml/2006/main'><w:body><w:p><w:r><w:t>\(longText)</w:t></w:r></w:p></w:body></w:document>"])
        try archive(odt, ["content.xml": "<office:document-content xmlns:office='urn:oasis:names:tc:opendocument:xmlns:office:1.0' xmlns:text='urn:oasis:names:tc:opendocument:xmlns:text:1.0'><office:body><office:text><text:p>\(longText)</text:p></office:text></office:body></office:document-content>"])
        let library = try DocumentLibrary(databaseURL: root.appendingPathComponent("db.sqlite"))
        let summary = try await library.refresh(roots: [docs], useOCR: false) { _ in }
        XCTAssertEqual(summary.indexed, 2)
        let files = try await library.searchFiles(query: "2025")
        XCTAssertEqual(Set(files.map(\.fileName)), ["2025.docx", "2025.odt"])
        XCTAssertTrue(files.allSatisfy { $0.kind == .fileName && $0.matchRanges.isEmpty })
        let content = try await library.search(query: "2025")
        XCTAssertTrue(content.isEmpty)
        for url in [docx, odt] {
            let extracted = try await DocumentExtractor.extract(url: url, useOCR: false)
            XCTAssertGreaterThan(extracted.segments.count, 1)
            let preview = try await DocumentExtractor.previewText(url: url)
            XCTAssertEqual(preview.trimmingCharacters(in: .whitespacesAndNewlines), longText)
        }
    }

    func testLiteralNamesIndependentLimitsAndRefresh() async throws {
        let docs = root.appendingPathComponent("parent2025")
        let named = docs.appendingPathComponent("2025_100%.txt")
        try write(named, "filename only")
        try write(docs.appendingPathComponent("invoice_İŞIK_ÆØÅ.txt"), "ordinary")
        try write(docs.appendingPathComponent("plain.txt"), "ordinary")
        for index in 0..<205 { try write(docs.appendingPathComponent("content\(index).txt"), "2025 search content") }
        let library = try DocumentLibrary(databaseURL: root.appendingPathComponent("db.sqlite"))
        _ = try await library.refresh(roots: [docs], useOCR: false) { _ in }
        let files = try await library.searchFiles(query: "2025", limit: 1)
        XCTAssertEqual(files.map(\.url), [named])
        let content = try await library.search(query: "2025", limit: 200)
        XCTAssertEqual(content.count, 200)
        XCTAssertTrue(Set(files.map(\.id)).isDisjoint(with: Set(content.map(\.id))))
        let percent = try await library.searchFiles(query: "%")
        XCTAssertEqual(percent.map(\.url), [named])
        let normalized = try await library.searchFiles(query: "“invoice_isik_æøa.txt”")
        XCTAssertEqual(normalized.count, 1)
        let extensionHits = try await library.searchFiles(query: ".txt", limit: 2)
        XCTAssertEqual(extensionHits.count, 2)
        let repeated = try await library.searchFiles(query: ".txt", limit: 2)
        XCTAssertEqual(extensionHits.map(\.id), repeated.map(\.id))
        let renamed = docs.appendingPathComponent("2026_100%.txt")
        try FileManager.default.moveItem(at: named, to: renamed)
        _ = try await library.refresh(roots: [docs], useOCR: false) { _ in }
        let oldName = try await library.searchFiles(query: "2025")
        XCTAssertTrue(oldName.isEmpty)
        let newName = try await library.searchFiles(query: "2026")
        XCTAssertEqual(newName.map(\.url), [renamed])
        try FileManager.default.removeItem(at: renamed)
        _ = try await library.refresh(roots: [docs], useOCR: false) { _ in }
        let deleted = try await library.searchFiles(query: "2026")
        XCTAssertTrue(deleted.isEmpty)
        try await library.removeDocuments(outside: [])
        let removed = try await library.searchFiles(query: ".txt")
        XCTAssertTrue(removed.isEmpty)
    }

    func testLongPowerPointSlidePreviewHasNoChunkOverlap() async throws {
        let longText = "SLIDESTART " + String(repeating: "long slide passage ", count: 700) + " SLIDEEND"
        let url = root.appendingPathComponent("slides.pptx")
        func slide(_ text: String) -> String { "<p:sld xmlns:p='http://schemas.openxmlformats.org/presentationml/2006/main' xmlns:a='http://schemas.openxmlformats.org/drawingml/2006/main'><a:p><a:r><a:t>\(text)</a:t></a:r></a:p></p:sld>" }
        try archive(url, [
            "ppt/presentation.xml": "<p:presentation xmlns:p='http://schemas.openxmlformats.org/presentationml/2006/main' xmlns:r='http://schemas.openxmlformats.org/officeDocument/2006/relationships'><p:sldIdLst><p:sldId id='256' r:id='rId2'/><p:sldId id='257' r:id='rId1'/></p:sldIdLst></p:presentation>",
            "ppt/_rels/presentation.xml.rels": "<Relationships><Relationship Id='rId1' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide' Target='slides/slide1.xml'/><Relationship Id='rId2' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide' Target='slides/slide2.xml'/></Relationships>",
            "ppt/slides/slide2.xml": slide(longText),
            "ppt/slides/slide1.xml": slide("FINALSLIDE")
        ])
        let extracted = try await DocumentExtractor.extract(url: url, useOCR: false)
        XCTAssertGreaterThan(extracted.segments.count, 2)
        let preview = try await DocumentExtractor.previewText(url: url)
        XCTAssertEqual(preview, "Slayt 1\n" + longText + "\n\nSlayt 2\nFINALSLIDE\n")
    }
}
