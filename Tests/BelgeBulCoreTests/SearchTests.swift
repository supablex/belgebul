import XCTest
@testable import BelgeBulCore
#if canImport(PDFKit) && canImport(AppKit) && canImport(CoreText)
import PDFKit
import AppKit
import CoreText
import CoreGraphics
#endif

final class SearchTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws { dir = FileManager.default.temporaryDirectory.appendingPathComponent("BelgeBulTests-" + UUID().uuidString); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func write(_ name: String, _ text: String) throws -> URL { let u = dir.appendingPathComponent(name); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(text.utf8).write(to: u); return u }
    private func library() throws -> DocumentLibrary { try DocumentLibrary(databaseURL: dir.appendingPathComponent("library.sqlite")) }

    func testTurkishNorwegianAndPunctuationMatching() async throws {
        let root = dir.appendingPathComponent("docs"); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("İSTANBUL ağacı ÆØÅ emoji 🧪 unique-punctuation".utf8).write(to: root.appendingPathComponent("a.txt"))
        let lib = try library(); _ = try await lib.refresh(roots: [root], useOCR: false) { _ in }
        let istanbul = try await lib.search(query: "istanbul"); let norwegian = try await lib.search(query: "ÆØÅ"); let punctuation = try await lib.search(query: "unique-punctuation"); let emoji = try await lib.search(query: "istanbul")
        let noMatch = try await lib.search(query: "!!!"); XCTAssertFalse(istanbul.isEmpty); XCTAssertFalse(norwegian.isEmpty); XCTAssertFalse(punctuation.isEmpty); XCTAssertTrue(noMatch.isEmpty)
        let hit = try XCTUnwrap(emoji.first); XCTAssertEqual(hit.matchRanges.first?.location, 0)
    }

    func testPersistenceEditDeleteRenameAndRemoveOutsideRoots() async throws {
        let root = dir.appendingPathComponent("root"); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let old = try write("root/nested/old.txt", "persisted phrase")
        let db = dir.appendingPathComponent("db.sqlite"); let a = try DocumentLibrary(databaseURL: db); _ = try await a.refresh(roots: [root], useOCR: false) { _ in }
        let b = try DocumentLibrary(databaseURL: db); let persisted = try await b.search(query: "persisted"); XCTAssertEqual(persisted.count, 1)
        try Data("edited phrase".utf8).write(to: old); _ = try await b.refresh(roots: [root], useOCR: false) { _ in }; let edited = try await b.search(query: "edited"); let stale = try await b.search(query: "persisted"); XCTAssertEqual(edited.count, 1); XCTAssertTrue(stale.isEmpty)
        let renamed = root.appendingPathComponent("nested/renamed.txt"); try FileManager.default.moveItem(at: old, to: renamed); _ = try await b.refresh(roots: [root], useOCR: false) { _ in }; let renamedStats = try await b.stats(); XCTAssertEqual(renamedStats.documents, 1)
        try FileManager.default.removeItem(at: renamed); _ = try await b.refresh(roots: [root], useOCR: false) { _ in }; let emptyStats = try await b.stats(); XCTAssertEqual(emptyStats.documents, 0)
        let outside = try write("outside.txt", "outside phrase"); _ = try await b.refresh(roots: [outside.deletingLastPathComponent()], useOCR: false) { _ in }; try await b.removeDocuments(outside: [root]); let outsideMatches = try await b.search(query: "outside"); XCTAssertTrue(outsideMatches.isEmpty)
    }

    func testCancellationDoesNotPurgeExistingIndex() async throws {
        let root = dir.appendingPathComponent("many"); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for i in 0..<200 { _ = try write("many/\(i).txt", String(repeating: "cancel phrase \(i) ", count: 100)) }
        let lib = try library(); _ = try await lib.refresh(roots: [root], useOCR: false) { _ in }
        let task = Task { try await lib.refresh(roots: [root], useOCR: false) { _ in } }
        task.cancel(); let summary = try await task.value; XCTAssertTrue(summary.cancelled); let preserved = try await lib.stats(); XCTAssertGreaterThan(preserved.documents, 0)
    }

    func testRealDocxAndOdtArchivesWithLargeXML() async throws {
        let root = dir.appendingPathComponent("archives"); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let phrase = "archive-unique-\(UUID().uuidString)"
        let body = String(repeating: "<w:p><w:r><w:t>padding</w:t></w:r></w:p>", count: 5000) + "<w:p><w:r><w:t>\(phrase)</w:t><w:tab/><w:t>tail</w:t></w:r></w:p>"
        let docx = try makeArchive(name: "large.docx", entries: ["word/document.xml": "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>\(body)</w:body></w:document>"])
        let odt = try makeArchive(name: "large.odt", entries: ["content.xml": "<office:document-content xmlns:office=\"urn:oasis:names:tc:opendocument:xmlns:office:1.0\" xmlns:text=\"urn:oasis:names:tc:opendocument:xmlns:text:1.0\"><text:p>\(phrase) æøå</text:p><text:p>second</text:p></office:document-content>"])
        let d = try await DocumentExtractor.extract(url: docx, useOCR: false); XCTAssertTrue(d.segments.map(\.text).joined().contains(phrase))
        let o = try await DocumentExtractor.extract(url: odt, useOCR: false); XCTAssertTrue(o.segments.map(\.text).joined().contains(phrase)); XCTAssertTrue(o.segments.map(\.text).joined().contains("æøå"))
        let malformed = try makeArchive(name: "bad.docx", entries: ["word/document.xml": "<w:document><w:body><w:t>unterminated"])
        do { _ = try await DocumentExtractor.extract(url: malformed, useOCR: false); XCTFail("malformed XML should fail") } catch { }
    }

    #if canImport(PDFKit) && canImport(AppKit) && canImport(CoreText)
    func testPDFPageThreeTextIsIndexed() async throws {
        let pdfURL = dir.appendingPathComponent("pages.pdf"); var media = CGRect(x: 0, y: 0, width: 500, height: 500); let ctx = CGContext(pdfURL as CFURL, mediaBox: &media, nil)!; let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        for i in 1...3 { ctx.beginPage(mediaBox: &media); let value = i == 3 ? "pdf-page-three-unique" : "page-\(i)"; let line = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: [.font: font])); ctx.textPosition = CGPoint(x: 40, y: 400); CTLineDraw(line, ctx); ctx.endPage() }; ctx.closePDF()
        let extracted = try await DocumentExtractor.extract(url: pdfURL, useOCR: false); XCTAssertTrue(extracted.segments.contains(where: { $0.pageIndex == 2 && $0.text.contains("pdf-page-three-unique") }))
    }

    func testOCRPDFProducesSearchableTextAndUTF16Regions() async throws {
        if ProcessInfo.processInfo.environment["BELGEBUL_SKIP_VISION_TEST"] == "1" { throw XCTSkip("Vision unavailable in this test environment") }
        let colorSpace = CGColorSpaceCreateDeviceRGB(); let raw = UnsafeMutablePointer<UInt8>.allocate(capacity: 900 * 300 * 4); defer { raw.deallocate() }; let bitmap = CGContext(data: raw, width: 900, height: 300, bitsPerComponent: 8, bytesPerRow: 900 * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!; bitmap.setFillColor(NSColor.white.cgColor); bitmap.fill(CGRect(x: 0, y: 0, width: 900, height: 300)); let line = CTLineCreateWithAttributedString(NSAttributedString(string: "searchable OCR phrase", attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 42, nil), .foregroundColor: NSColor.black.cgColor])); bitmap.textPosition = CGPoint(x: 40, y: 120); CTLineDraw(line, bitmap); let image = bitmap.makeImage()!
        let url = dir.appendingPathComponent("ocr.pdf"); var box = CGRect(x: 0, y: 0, width: 900, height: 300); let pdfContext = CGContext(url as CFURL, mediaBox: &box, nil)!; pdfContext.beginPDFPage(nil); pdfContext.draw(image, in: box); pdfContext.endPDFPage(); pdfContext.closePDF()
        XCTAssertNotNil(PDFDocument(url: url)); XCTAssertEqual(PDFDocument(url: url)?.pageCount, 1)
        let result = try await DocumentExtractor.extract(url: url, useOCR: true); XCTAssertTrue(result.segments.map(\.text).joined(separator: " ").localizedCaseInsensitiveContains("searchable")); XCTAssertTrue(result.segments.contains(where: { !$0.ocrRegions.isEmpty }))
    }
    #endif

    func testChunkingDoesNotSplitEmojiOrCombiningText() async throws {
        let url = try write("boundary.txt", String(repeating: "x", count: 7_998) + "🧪e\u{301} tail")
        let result = try await DocumentExtractor.extract(url: url, useOCR: false); let joined = result.segments.map(\.text).joined(); XCTAssertTrue(joined.contains("🧪e\u{301} tail")); XCTAssertTrue(joined.precomposedStringWithCanonicalMapping.contains("é tail"))
    }

    private func makeArchive(name: String, entries: [String: String]) throws -> URL {
        let staging = dir.appendingPathComponent("stage-" + UUID().uuidString); try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        for (path, value) in entries { let u = staging.appendingPathComponent(path); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(value.utf8).write(to: u) }
        let archive = dir.appendingPathComponent(name); let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/zip"); p.currentDirectoryURL = staging; p.arguments = ["-q", "-r", archive.path, "."]; try p.run(); p.waitUntilExit(); XCTAssertEqual(p.terminationStatus, 0); return archive
    }
}
