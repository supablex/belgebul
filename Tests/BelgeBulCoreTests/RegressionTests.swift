import XCTest
import CoreGraphics
import CoreText
import AppKit
@testable import BelgeBulCore

final class RegressionTests: XCTestCase {
    func testMultilingualUTF16AndPrefixHighlight() {
        let source = "🧪 IŞIK İstanbul ıslak ÆØÅ blåbær"
        let ranges = TextMatcher.ranges(in: source, query: "isik istanbul")
        XCTAssertEqual(ranges.map { (source as NSString).substring(with: $0) }, ["IŞIK İstanbul"])
        XCTAssertEqual(ranges.first?.location, 3)
        XCTAssertEqual(TextMatcher.ranges(in: source, query: "ista").map { (source as NSString).substring(with: $0) }, ["İstanbul"])
        XCTAssertEqual(TextMatcher.ranges(in: source, query: "æøå").count, 1)
        XCTAssertEqual(TextMatcher.ranges(in: "e\u{301}cole", query: "ecole"), [NSRange(location: 0, length: 6)])
    }
    func testUTF16TextDecoding() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try "İstanbul æøå English".data(using: .utf16)!.write(to: url)
        let extracted = try await DocumentExtractor.extract(url: url, useOCR: false)
        XCTAssertEqual(extracted.segments.first?.text, "İstanbul æøå English")
    }
    func testWarningsSurviveIncrementalScanAndUnreadableRoot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var box = CGRect(x: 0, y: 0, width: 500, height: 500)
        let context = try XCTUnwrap(CGContext(root.appendingPathComponent("mixed.pdf") as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "searchable phrase", attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 20, nil)]))
        context.textPosition = CGPoint(x: 30, y: 300); CTLineDraw(line, context); context.endPDFPage()
        context.beginPDFPage(nil); context.endPDFPage(); context.closePDF()
        let library = try DocumentLibrary(databaseURL: root.appendingPathComponent("index.sqlite"))
        let initial = try await library.refresh(roots: [root], useOCR: false) { _ in }
        let repeated = try await library.refresh(roots: [root], useOCR: false) { _ in }
        XCTAssertEqual(initial.issues.map(\.message), repeated.issues.map(\.message))
        XCTAssertTrue(initial.issues.first?.message.contains("2") == true)
        let missing = root.appendingPathComponent("missing")
        let failed = try await library.refresh(roots: [missing], useOCR: false) { _ in }
        XCTAssertFalse(failed.issues.isEmpty)
        let hits = try await library.search(query: "searchable phrase")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.matchRanges.count, 1)
        XCTAssertEqual(hits.first.map { ($0.segment.text as NSString).substring(with: $0.matchRanges[0]) }, "searchable phrase")
    }
}
