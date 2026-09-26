import XCTest
@testable import BelgeBulCore

final class OriginalRendererTests: XCTestCase {
    func testBestPageUsesWordsAroundTheMatch() {
        let pages = ["Innledning om fordøyelse og magesekk", "Akutt pankreatitt gir sterke smerter i øvre abdomen", "Behandling av pankreatitt: væske og smertelindring"]
        let filler = String(repeating: "lorem ", count: 120)
        let segment = pages.joined(separator: ". \(filler)")
        let second = (segment as NSString).range(of: "pankreatitt", options: .backwards)
        XCTAssertEqual(TextMatcher.bestPage(pageTexts: pages, segmentText: segment, anchor: second), 2)
        let first = (segment as NSString).range(of: "pankreatitt")
        XCTAssertEqual(TextMatcher.bestPage(pageTexts: pages, segmentText: segment, anchor: first), 1)
        XCTAssertEqual(TextMatcher.bestPage(pageTexts: ["same", "same", "same"], segmentText: "same", anchor: NSRange(location: 0, length: 4), hint: 2), 2)
    }

    func testRendersDocxToCachedPDF() async throws {
        try XCTSkipUnless(OriginalRenderer.isAvailable, "LibreOffice is not installed")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("BelgeBulRender-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let staging = dir.appendingPathComponent("stage")
        try FileManager.default.createDirectory(at: staging.appendingPathComponent("word"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging.appendingPathComponent("_rels"), withIntermediateDirectories: true)
        try Data(#"<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>"#.utf8).write(to: staging.appendingPathComponent("[Content_Types].xml"))
        try Data(#"<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>"#.utf8).write(to: staging.appendingPathComponent("_rels/.rels"))
        try Data(#"<?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Rendered original layout</w:t></w:r></w:p></w:body></w:document>"#.utf8).write(to: staging.appendingPathComponent("word/document.xml"))
        let docx = dir.appendingPathComponent("render.docx")
        let zip = Process(); zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip"); zip.currentDirectoryURL = staging
        zip.arguments = ["-q", "-r", docx.path, "."]; try zip.run(); zip.waitUntilExit()

        let renderer = OriginalRenderer(cacheDirectory: dir.appendingPathComponent("cache"))
        let pdf = try await renderer.pdf(for: docx)
        let data = try Data(contentsOf: pdf)
        XCTAssertTrue(data.starts(with: Array("%PDF".utf8)))
        let again = try await renderer.pdf(for: docx)
        XCTAssertEqual(again, pdf, "A second request uses the cache")

        let copy = dir.appendingPathComponent("render-copy.docx")
        try FileManager.default.copyItem(at: docx, to: copy)
        try Data("changed".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        await renderer.prefetch([copy, dir.appendingPathComponent("notes.txt")], soon: false)
        let previews = dir.appendingPathComponent("cache/Previews")
        let deadline = Date().addingTimeInterval(60)
        while (try FileManager.default.contentsOfDirectory(atPath: previews.path)).count < 2, Date() < deadline {
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: previews.path).count, 2, "Only the Office file is pre-rendered")
    }
}
