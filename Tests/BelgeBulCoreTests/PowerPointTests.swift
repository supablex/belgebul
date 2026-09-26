import XCTest
@testable import BelgeBulCore

final class PowerPointTests: XCTestCase {
    func testMalformedPPTXIsRejected() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pptx")
        try Data("broken".utf8).write(to: url); defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try PowerPointExtractor.extract(url: url))
    }

    func testPPTXSlideOrderAndUnicode() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("ppt/_rels"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("ppt/slides"), withIntermediateDirectories: true)
        let pres = #"<p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><p:sldIdLst><p:sldId r:id="rId2"/><p:sldId r:id="rId1"/></p:sldIdLst></p:presentation>"#
        let rels = #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide2.xml"/></Relationships>"#
        let slide1 = #"<p:sld xmlns:p="p" xmlns:a="a"><a:t>English æøå</a:t></p:sld>"#
        let slide2 = #"<p:sld xmlns:p="p" xmlns:a="a"><a:t>Türkçe İİıı</a:t></p:sld>"#
        try Data(pres.utf8).write(to: root.appendingPathComponent("ppt/presentation.xml")); try Data(rels.utf8).write(to: root.appendingPathComponent("ppt/_rels/presentation.xml.rels")); try Data(slide1.utf8).write(to: root.appendingPathComponent("ppt/slides/slide1.xml")); try Data(slide2.utf8).write(to: root.appendingPathComponent("ppt/slides/slide2.xml"))
        let zip = root.appendingPathExtension("pptx"); let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/zip"); p.arguments = ["-qr", zip.path, "ppt"]; p.currentDirectoryURL = root; try p.run(); p.waitUntilExit(); defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: zip) }
        let document = try PowerPointExtractor.extract(url: zip)
        XCTAssertEqual(document.segments.first?.slideIndex, 0); XCTAssertTrue(document.segments.first?.text.contains("Türkçe") == true); XCTAssertTrue(document.segments.last?.text.contains("English") == true)
    }
}
