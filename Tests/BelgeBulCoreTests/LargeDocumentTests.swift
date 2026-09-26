import Foundation
import XCTest
@testable import BelgeBulCore

/// Regression coverage for archives whose on-disk or expanded size used to be
/// rejected before the document XML could be indexed.
final class LargeDocumentTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BelgeBulLargeDocumentTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testDocxLargerThan100MiBIsIndexed() async throws {
        let phrase = "sparse-docx-token-\(UUID().uuidString)"
        let docx = try makeLargeDocx(phrase: phrase)
        XCTAssertGreaterThan(try fileSize(docx), 100 * 1024 * 1024)

        let library = try DocumentLibrary(databaseURL: root.appendingPathComponent("index.sqlite"))
        let summary = try await library.refresh(roots: [root], useOCR: false) { _ in }
        XCTAssertFalse(summary.cancelled)
        XCTAssertTrue(summary.issues.isEmpty, "large DOCX should be indexed: \(summary.issues)")
        let hits = try await library.search(query: phrase)
        XCTAssertEqual(hits.count, 1)
    }

    func testCompressedDocxWithXmlLargerThan20MiBIndexesTokenAtEnd() async throws {
        let phrase = "expanded-xml-end-token-\(UUID().uuidString)"
        _ = try makeLargeXmlDocx(phrase: phrase)

        let library = try DocumentLibrary(databaseURL: root.appendingPathComponent("index.sqlite"))
        let summary = try await library.refresh(roots: [root], useOCR: false) { _ in }
        XCTAssertFalse(summary.cancelled)
        XCTAssertTrue(summary.issues.isEmpty, "expanded XML should be indexed: \(summary.issues)")
        let hits = try await library.search(query: phrase)
        XCTAssertEqual(hits.count, 1)
    }

    func testDocxWithMoreThan400MiBExpandedIrrelevantMediaIsIndexed() async throws {
        let phrase = "expanded-media-token-\(UUID().uuidString)"
        let staging = root.appendingPathComponent("expanded-media-stage")
        try makeDocxStructure(at: staging, phrase: phrase)
        let mediaDirectory = staging.appendingPathComponent("word/media")
        try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        let media = mediaDirectory.appendingPathComponent("compressed-zeroes.bin")
        FileManager.default.createFile(atPath: media.path, contents: nil)
        let handle = try FileHandle(forWritingTo: media)
        try handle.truncate(atOffset: 401 * 1024 * 1024)
        try handle.close()
        let docx = try zip(staging: staging, name: "large-expanded-media.docx", stored: false)
        XCTAssertLessThan(try fileSize(docx), 10 * 1024 * 1024)

        let library = try DocumentLibrary(databaseURL: root.appendingPathComponent("index.sqlite"))
        let summary = try await library.refresh(roots: [root], useOCR: false) { _ in }
        XCTAssertTrue(summary.issues.isEmpty, "expanded media should not prevent indexing: \(summary.issues)")
        let hits = try await library.search(query: phrase)
        XCTAssertEqual(hits.count, 1)
    }

    private func makeLargeDocx(phrase: String) throws -> URL {
        let staging = root.appendingPathComponent("docx-stage")
        try makeDocxStructure(at: staging, phrase: phrase)

        // A sparse source keeps the test cheap while zip -0 makes the archive
        // itself exceed the former 100 MiB input limit.
        let media = staging.appendingPathComponent("word/media/sparse.bin")
        try FileManager.default.createDirectory(at: media.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: media.path, contents: nil)
        let handle = try FileHandle(forWritingTo: media)
        try handle.truncate(atOffset: 101 * 1024 * 1024)
        try handle.close()
        return try zip(staging: staging, name: "large-input.docx", stored: true)
    }

    private func makeLargeXmlDocx(phrase: String) throws -> URL {
        let staging = root.appendingPathComponent("xml-stage")
        try makeDocxStructure(at: staging, phrase: nil)
        let document = staging.appendingPathComponent("word/document.xml")
        let handle = try FileHandle(forWritingTo: document)
        defer { try? handle.close() }
        try handle.write(contentsOf: Data("<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>".utf8))
        let paragraphText = String(repeating: "padding ", count: 128)
        let padding = Data("<w:p><w:r><w:t>\(paragraphText)</w:t></w:r></w:p>\n".utf8)
        let paragraphCount = 21 * 1024 * 1024 / paragraphText.utf8.count + 1
        for _ in 0..<paragraphCount {
            try handle.write(contentsOf: padding)
        }
        try handle.write(contentsOf: Data("<w:p><w:r><w:t>\(phrase)</w:t></w:r></w:p></w:body></w:document>".utf8))
        XCTAssertGreaterThan(paragraphText.utf8.count * paragraphCount, 20 * 1024 * 1024)
        return try zip(staging: staging, name: "large-expanded-xml.docx", stored: false)
    }

    private func makeDocxStructure(at staging: URL, phrase: String?) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: staging.appendingPathComponent("word"), withIntermediateDirectories: true)
        let contentTypes = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"xml\" ContentType=\"application/xml\"/><Default Extension=\"bin\" ContentType=\"application/octet-stream\"/><Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/></Types>"
        let rels = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/></Relationships>"
        let text = phrase.map { "<w:p><w:r><w:t>\($0)</w:t></w:r></w:p>" } ?? "<w:p><w:r><w:t>padding</w:t></w:r></w:p>"
        let document = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>\(text)</w:body></w:document>"
        try Data(contentTypes.utf8).write(to: staging.appendingPathComponent("[Content_Types].xml"))
        try fm.createDirectory(at: staging.appendingPathComponent("_rels"), withIntermediateDirectories: true)
        try Data(rels.utf8).write(to: staging.appendingPathComponent("_rels/.rels"))
        try Data(document.utf8).write(to: staging.appendingPathComponent("word/document.xml"))
    }

    private func zip(staging: URL, name: String, stored: Bool) throws -> URL {
        let archive = root.appendingPathComponent(name)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = staging
        process.arguments = ["-q", stored ? "-0" : "-9", "-r", archive.path, "."]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return archive
    }

    private func fileSize(_ url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }
}
