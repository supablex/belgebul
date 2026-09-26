import XCTest
@testable import BelgeBulCore

final class TableAndNotesTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("BelgeBulTableTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func makeArchive(name: String, entries: [String: String]) throws -> URL {
        let staging = dir.appendingPathComponent("stage-" + UUID().uuidString)
        for (path, value) in entries {
            let url = staging.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(value.utf8).write(to: url)
        }
        let archive = dir.appendingPathComponent(name)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = staging
        process.arguments = ["-q", "-r", archive.path, "."]
        try process.run(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return archive
    }

    func testDocxTableRowsStayOnOneLine() async throws {
        func cell(_ paragraphs: String...) -> String { "<w:tc><w:tcPr/>" + paragraphs.map { "<w:p><w:r><w:t>\($0)</w:t></w:r></w:p>" }.joined() + "</w:tc>" }
        let emptyCell = "<w:tc><w:p/></w:tc>"
        let nested = "<w:tc><w:tbl><w:tr>\(cell("x"))\(cell("y"))</w:tr><w:tr>\(cell("z"))\(cell("w"))</w:tr></w:tbl><w:p/></w:tc>"
        let body = "<w:p><w:r><w:t>Før tabellen</w:t></w:r></w:p>"
            + "<w:tbl><w:tr>\(cell("Legemiddel"))\(cell("Dose"))\(cell("Merknad"))</w:tr>"
            + "<w:tr>\(cell("Paracetamol"))\(cell("1 g", "x 4"))\(emptyCell)</w:tr>"
            + "<w:tr>\(emptyCell)\(emptyCell)\(emptyCell)</w:tr>"
            + "<w:tr>\(cell("Nestet"))\(nested)\(cell("slutt"))</w:tr></w:tbl>"
            + "<w:p><w:r><w:t>Etter tabellen</w:t></w:r></w:p>"
        let docx = try makeArchive(name: "table.docx", entries: ["word/document.xml": "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>\(body)</w:body></w:document>"])
        let text = try await DocumentExtractor.previewText(url: docx)
        XCTAssertEqual(text, "\nFør tabellen\nLegemiddel │ Dose │ Merknad\nParacetamol │ 1 g x 4 │ \nNestet │ x │ y; z │ w │ slutt\nEtter tabellen\n")
    }

    func testOdtTableRowsStayOnOneLine() async throws {
        let content = """
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0"><office:body><office:text>\
        <text:p>Intro</text:p><table:table><table:table-row><table:table-cell table:number-columns-spanned="2"><text:p>Overskrift</text:p></table:table-cell><table:covered-table-cell/></table:table-row>\
        <table:table-row><table:table-cell><text:p>A</text:p></table:table-cell><table:table-cell><text:p>B</text:p><text:p>B2</text:p></table:table-cell></table:table-row></table:table>\
        <text:p>Slutt</text:p></office:text></office:body></office:document-content>
        """
        let odt = try makeArchive(name: "table.odt", entries: ["content.xml": content])
        let text = try await DocumentExtractor.previewText(url: odt)
        XCTAssertEqual(text, "\nIntro\nOverskrift\nA │ B B2\nSlutt\n")
    }

    func testPowerPointNotesAndTablesAreSearchable() async throws {
        let p = "http://schemas.openxmlformats.org/presentationml/2006/main"
        let a = "http://schemas.openxmlformats.org/drawingml/2006/main"
        let r = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        func slide(_ inner: String) -> String { "<p:sld xmlns:p='\(p)' xmlns:a='\(a)'><p:cSld><p:spTree>\(inner)</p:spTree></p:cSld></p:sld>" }
        let title = "<p:sp><p:txBody><a:p><a:r><a:t>Akutt pankreatitt</a:t></a:r></a:p></p:txBody></p:sp>"
        let table = "<p:graphicFrame><a:graphic><a:graphicData><a:tbl><a:tr><a:tc><a:txBody><a:p><a:r><a:t>Symptom</a:t></a:r></a:p></a:txBody></a:tc><a:tc><a:txBody><a:p><a:r><a:t>Tiltak</a:t></a:r></a:p></a:txBody></a:tc></a:tr><a:tr><a:tc><a:txBody><a:p><a:r><a:t>Smerte</a:t></a:r></a:p></a:txBody></a:tc><a:tc><a:txBody><a:p><a:r><a:t>Analgetika</a:t></a:r></a:p></a:txBody></a:tc></a:tr></a:tbl></a:graphicData></a:graphic></p:graphicFrame>"
        let notes = "<p:notes xmlns:p='\(p)' xmlns:a='\(a)'><p:cSld><p:spTree>"
            + "<p:sp><p:nvSpPr><p:nvPr><p:ph type='sldImg'/></p:nvPr></p:nvSpPr></p:sp>"
            + "<p:sp><p:nvSpPr><p:nvPr><p:ph type='body' idx='1'/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:r><a:t>Husk væskebehandling</a:t></a:r></a:p></p:txBody></p:sp>"
            + "<p:sp><p:nvSpPr><p:nvPr><p:ph type='sldNum' idx='10'/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:fld type='slidenum'><a:t>1</a:t></a:fld></a:p></p:txBody></p:sp>"
            + "</p:spTree></p:cSld></p:notes>"
        let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let pptx = try makeArchive(name: "notes.pptx", entries: [
            "ppt/presentation.xml": "<p:presentation xmlns:p='\(p)' xmlns:r='\(r)'><p:sldIdLst><p:sldId id='256' r:id='rId1'/><p:sldId id='257' r:id='rId2'/></p:sldIdLst></p:presentation>",
            "ppt/_rels/presentation.xml.rels": "<Relationships><Relationship Id='rId1' Type='\(rel)/slide' Target='slides/slide1.xml'/><Relationship Id='rId2' Type='\(rel)/slide' Target='slides/slide2.xml'/></Relationships>",
            "ppt/slides/slide1.xml": slide(title + table),
            "ppt/slides/_rels/slide1.xml.rels": "<Relationships><Relationship Id='rId2' Type='\(rel)/notesSlide' Target='../notesSlides/notesSlide1.xml'/></Relationships>",
            "ppt/notesSlides/notesSlide1.xml": notes,
            "ppt/slides/slide2.xml": slide("<p:sp><p:txBody><a:p><a:r><a:t>Uten notater</a:t></a:r></a:p></p:txBody></p:sp>"),
        ])
        let document = try PowerPointExtractor.extract(url: pptx)
        XCTAssertEqual(document.segments.map(\.slideIndex), [0, 1])
        XCTAssertEqual(document.segments[0].text, "Akutt pankreatitt\nSymptom │ Tiltak\nSmerte │ Analgetika\n\nNotlar:\nHusk væskebehandling\n")
        XCTAssertEqual(document.fullText, "Slayt 1\nAkutt pankreatitt\nSymptom │ Tiltak\nSmerte │ Analgetika\n\nNotlar:\nHusk væskebehandling\n\nSlayt 2\nUten notater\n")

        let library = try DocumentLibrary(databaseURL: dir.appendingPathComponent("index.sqlite"))
        _ = try await library.refresh(roots: [pptx.deletingLastPathComponent()], useOCR: false) { _ in }
        let hits = try await library.search(query: "væskebehandling")
        XCTAssertEqual(hits.first?.fileName, "notes.pptx")
        XCTAssertEqual(hits.first?.segment.slideIndex, 0)
    }
}
