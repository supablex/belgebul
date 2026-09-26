import Foundation
import XCTest
@testable import BelgeBulCore

final class FilenameSearchTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("BelgeBulFilenameTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testLiteralNormalizedBasenameSearchIncludesExtensionAndQuotes() async throws {
        let docs = root.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let url = try makeArchive(at: docs, name: "İnvoice_ÆØÅ_2025.docx", entry: "word/document.xml", xml: "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body><w:p><w:r><w:t>ordinary content</w:t></w:r></w:p></w:body></w:document>")
        _ = try makeArchive(at: docs, name: "report*2025.odt", entry: "content.xml", xml: "<office:document-content xmlns:office=\"urn:oasis:names:tc:opendocument:xmlns:office:1.0\" xmlns:text=\"urn:oasis:names:tc:opendocument:xmlns:text:1.0\"><text:p>other content</text:p></office:document-content>")
        let library = try DocumentLibrary(databaseURL: root.appendingPathComponent("index.sqlite"))
        _ = try await library.refresh(roots: [docs], useOCR: false) { _ in }

        let hits = try await library.searchFiles(query: "“invoice_æøå_2025.docx”")
        XCTAssertEqual(hits.count, 1)
        XCTAssertTrue(hits.first.map { $0.kind == .fileName } ?? false)
        XCTAssertEqual(hits.first?.segment.ordinal, 0)
        XCTAssertEqual(hits.first?.matchRanges, [])
        XCTAssertEqual(hits.first?.snippet, docs.path)
        let substringHits = try await library.searchFiles(query: "2025.doc")
        XCTAssertEqual(substringHits.first?.url, url)
        let wildcardHits = try await library.searchFiles(query: "*2025"); XCTAssertEqual(wildcardHits.count, 1)
    }

    func testRefreshRenameDeleteAndOutsideRoot() async throws {
        let docs = root.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let old = try makeArchive(at: docs, name: "old2025.odt", entry: "content.xml", xml: "<office:document-content xmlns:office=\"urn:oasis:names:tc:opendocument:xmlns:office:1.0\" xmlns:text=\"urn:oasis:names:tc:opendocument:xmlns:text:1.0\"><text:p>content</text:p></office:document-content>")
        let library = try DocumentLibrary(databaseURL: root.appendingPathComponent("rename.sqlite"))
        _ = try await library.refresh(roots: [docs], useOCR: false) { _ in }
        let oldHits = try await library.searchFiles(query: "old2025"); XCTAssertEqual(oldHits.count, 1)
        let renamed = docs.appendingPathComponent("renamed2025.odt")
        try FileManager.default.moveItem(at: old, to: renamed)
        _ = try await library.refresh(roots: [docs], useOCR: false) { _ in }
        let staleHits = try await library.searchFiles(query: "old2025"); XCTAssertTrue(staleHits.isEmpty)
        let renamedHits = try await library.searchFiles(query: "renamed2025"); XCTAssertEqual(renamedHits.count, 1)
        try FileManager.default.removeItem(at: renamed)
        _ = try await library.refresh(roots: [docs], useOCR: false) { _ in }
        let deletedHits = try await library.searchFiles(query: "renamed2025"); XCTAssertTrue(deletedHits.isEmpty)
        let outside = try makeArchive(at: root, name: "outside2025.odt", entry: "content.xml", xml: "<office:document-content xmlns:office=\"urn:oasis:names:tc:opendocument:xmlns:office:1.0\" xmlns:text=\"urn:oasis:names:tc:opendocument:xmlns:text:1.0\"><text:p>outside</text:p></office:document-content>")
        _ = try await library.refresh(roots: [root], useOCR: false) { _ in }
        try await library.removeDocuments(outside: [docs])
        let outsideHits = try await library.searchFiles(query: outside.lastPathComponent); XCTAssertTrue(outsideHits.isEmpty)
    }

    func testPreviewDoesNotRepeatSegmentOverlap() async throws {
        let value = String(repeating: "padding ", count: 1_100) + "END-MARKER"
        let url = root.appendingPathComponent("long.txt")
        try Data(value.utf8).write(to: url)
        let preview = try await DocumentExtractor.previewText(url: url)
        XCTAssertEqual(preview, value)
        XCTAssertEqual(preview.components(separatedBy: "END-MARKER").count, 2)
    }

    func testPPTXPreviewPreservesSlideOrderAndLabels() async throws {
        let pptx = try makePPTX(name: "ordered.pptx", slides: ["FIRST-" + String(repeating: "x", count: 8_100), "SECOND-END"])
        let preview = try await DocumentExtractor.previewText(url: pptx)
        XCTAssertTrue(preview.hasPrefix("Slayt 1\nFIRST-"))
        XCTAssertTrue(preview.contains("Slayt 2\nSECOND-END"))
        let first = try XCTUnwrap(preview.range(of: "Slayt 1")).lowerBound
        let second = try XCTUnwrap(preview.range(of: "Slayt 2")).lowerBound
        XCTAssertLessThan(first, second)
    }

    private func makeArchive(at directory: URL, name: String, entry: String, xml: String) throws -> URL {
        let staging = root.appendingPathComponent("stage-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: staging.appendingPathComponent(entry).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(xml.utf8).write(to: staging.appendingPathComponent(entry))
        let archive = directory.appendingPathComponent(name)
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/zip"); process.currentDirectoryURL = staging; process.arguments = ["-q", "-r", archive.path, "."]
        try process.run(); process.waitUntilExit(); XCTAssertEqual(process.terminationStatus, 0)
        return archive
    }

    private func makePPTX(name: String, slides: [String]) throws -> URL {
        let staging = root.appendingPathComponent("pptx-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: staging.appendingPathComponent("ppt/slides/_rels"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging.appendingPathComponent("ppt/_rels"), withIntermediateDirectories: true)
        var ids = "", rels = ""
        for (index, _) in slides.enumerated() { let n = index + 1; ids += "<p:sldId id=\"\(255 + n)\" r:id=\"rId\(n)\"/>"; rels += "<Relationship Id=\"rId\(n)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide\" Target=\"slides/slide\(n).xml\"/>" }
        let presentation = "<p:presentation xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><p:sldIdLst>\(ids)</p:sldIdLst></p:presentation>"
        try Data(presentation.utf8).write(to: staging.appendingPathComponent("ppt/presentation.xml"))
        try Data("<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(rels)</Relationships>".utf8).write(to: staging.appendingPathComponent("ppt/_rels/presentation.xml.rels"))
        for (index, text) in slides.enumerated() { let xml = "<p:sld xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\"><p:cSld><p:spTree><p:sp><p:txBody><a:p xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"><a:r><a:t>\(text)</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>"; try Data(xml.utf8).write(to: staging.appendingPathComponent("ppt/slides/slide\(index + 1).xml")) }
        let archive = root.appendingPathComponent(name); let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/zip"); process.currentDirectoryURL = staging; process.arguments = ["-q", "-r", archive.path, "."]; try process.run(); process.waitUntilExit(); XCTAssertEqual(process.terminationStatus, 0); return archive
    }
}
