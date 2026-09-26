import XCTest
@testable import BelgeBulCore

final class ExtractorTests: XCTestCase {
    private func temporary(_ name: String, _ data: Data) throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + name)
        try data.write(to: u); return u
    }

    func testUnicodePlainTextIsPreserved() async throws {
        let url = try temporary("unicode.txt", Data("æøå ÆØÅ Iİıi\n\nİstanbul".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try await DocumentExtractor.extract(url: url, useOCR: false)
        XCTAssertTrue(document.segments.map(\.text).joined().contains("æøå ÆØÅ Iİıi"))
    }

    func testMalformedArchiveProducesActionableError() async throws {
        let url = try temporary("broken.docx", Data("not a zip".utf8)); defer { try? FileManager.default.removeItem(at: url) }
        do { _ = try await DocumentExtractor.extract(url: url, useOCR: false); XCTFail("expected failure") }
        catch let error as LocalizedError { XCTAssertTrue(error.errorDescription?.contains("ZIP") == true || error.errorDescription?.contains("okunamadı") == true) }
    }

    func testSupportedExtensionsIncludeWriterAndLegacyFormats() {
        XCTAssertTrue(DocumentExtractor.supportedExtensions.isSuperset(of: ["odt", "docx", "pdf", "doc", "md"]))
    }
}
