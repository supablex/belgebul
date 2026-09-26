import XCTest
@testable import BelgeBulCore

final class PhraseSearchTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("BelgeBulPhraseTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func write(_ name: String, _ text: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func library() throws -> DocumentLibrary {
        try DocumentLibrary(databaseURL: dir.appendingPathComponent("library.sqlite"))
    }

    private func refresh(_ library: DocumentLibrary, roots: [URL]) async throws {
        _ = try await library.refresh(roots: roots, useOCR: false) { _ in }
    }

    private func fileNames(_ hits: [SearchHit]) -> Set<String> {
        Set(hits.map(\.fileName))
    }

    func testUnquotedMultiwordQueriesRankByRelevanceWhileQuotedStayExact() async throws {
        let root = dir.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try write("docs/match.txt", "før ikke medikamentalle etter")
        try write("docs/reversed.txt", "medikamentalle then ikke")
        try write("docs/gapped.txt", "ikke relevant medikamentalle")
        try write("docs/punctuation.txt", "ikke, medikamentalle")
        try write("docs/one-term.txt", "ikke")
        try write("docs/prefix-only.txt", "ikke medikamentaller")
        try write("docs/unrelated.txt", "annet innhold")

        let library = try library()
        try await refresh(library, roots: [root])

        let unquoted = try await library.search(query: "ikke medikamentalle")
        let quoted = try await library.search(query: "\"ikke medikamentalle\"")
        let curlyQuoted = try await library.search(query: "“ikke medikamentalle”")
        XCTAssertEqual(fileNames(unquoted), ["match.txt", "reversed.txt", "gapped.txt", "punctuation.txt", "one-term.txt", "prefix-only.txt"])
        XCTAssertEqual(unquoted.first?.fileName, "match.txt")
        XCTAssertEqual(unquoted.last?.fileName, "one-term.txt")
        XCTAssertEqual(unquoted.last?.missingTerms, ["medikamentalle"])
        XCTAssertEqual(fileNames(quoted), ["match.txt"])
        XCTAssertEqual(fileNames(curlyQuoted), ["match.txt"])
        let exactUnquoted = try XCTUnwrap(unquoted.first)
        XCTAssertEqual(exactUnquoted.matchRanges.count, 1)
        XCTAssertEqual((exactUnquoted.segment.text as NSString).substring(with: exactUnquoted.matchRanges[0]), "ikke medikamentalle")
        let reversed = try XCTUnwrap(unquoted.first(where: { $0.fileName == "reversed.txt" }))
        XCTAssertEqual(reversed.matchRanges.map { (reversed.segment.text as NSString).substring(with: $0) }, ["medikamentalle", "ikke"])
    }

    func testSeparatedWordsInOneDocumentOutrankDocumentsWithOnlyOneWord() async throws {
        let root = dir.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let filler = String(repeating: "Dette er et avsnitt om noe annet. ", count: 40)
        try write("docs/a-only-behandling.txt", "Behandling av mange tilstander. Behandling og behandling.")
        try write("docs/b-only-pankreatit.txt", "Pankreatitt er en betennelse.")
        try write("docs/c-separated.txt", "Akutt pankreatitt\n\n\(filler)\n\nBehandling\nVæskebehandling og smertelindring.")
        try write("docs/d-adjacent.txt", "Pankreatitt behandling i akuttmottak.")
        try write("docs/e-long.txt", "Pankreatitt\n" + String(repeating: "fyll ", count: 4_000) + "\nBehandlingen er støttende.")
        try write("docs/f-only-behandling.txt", "Behandling.")
        try write("docs/g-only-behandling.txt", "Ny behandling.")

        let library = try library()
        try await refresh(library, roots: [root])
        let hits = try await library.search(query: "pankreatit behandling")
        var order: [String] = []
        for hit in hits where !order.contains(hit.fileName) { order.append(hit.fileName) }
        XCTAssertEqual(order.first, "d-adjacent.txt")
        XCTAssertEqual(Set(order.prefix(3)), ["d-adjacent.txt", "c-separated.txt", "e-long.txt"])
        XCTAssertEqual(order.dropFirst(3).first, "b-only-pankreatit.txt", "The rarer word ranks partial matches")
        XCTAssertEqual(Set(order.suffix(3)), ["a-only-behandling.txt", "f-only-behandling.txt", "g-only-behandling.txt"])
        XCTAssertEqual(hits.first(where: { $0.fileName == "c-separated.txt" })?.missingTerms, [])
        XCTAssertEqual(hits.first(where: { $0.fileName == "a-only-behandling.txt" })?.missingTerms, ["pankreatit"])
        let long = hits.filter { $0.fileName == "e-long.txt" }
        XCTAssertEqual(long.count, 2, "Words in different sections show both sections")
        XCTAssertEqual(Set(long.flatMap { hit in hit.matchRanges.map { (hit.segment.text as NSString).substring(with: $0) } }), ["Pankreatitt", "Behandlingen"])
    }

    func testUnquotedPhrasePrefixesRankFirstAndQuotesStayExact() async throws {
        let root = dir.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let unicodeText = "🧪 İKİ MEDİKAMENTELLE"
        try write("docs/partial.txt", "før ikke medikamentelle etter")
        try write("docs/reordered.txt", "medikamentelle før ikke")
        try write("docs/gapped.txt", "ikke relevant medikamentelle")
        try write("docs/first-token-prefix.txt", "ikkelig medikamentelle")
        try write("docs/quoted-exact.txt", "ikke medikamentelle")
        try write("docs/unrelated.txt", "ikke medisin")
        try write("docs/unicode-partial.txt", unicodeText)
        try write("docs/punctuation.txt", "ikke medikamentelle!")

        let library = try library()
        try await refresh(library, roots: [root])

        let partial = try await library.search(query: "ikke medika")
        XCTAssertEqual(Set(partial.prefix(3).map(\.fileName)), ["partial.txt", "quoted-exact.txt", "punctuation.txt"])
        XCTAssertEqual(partial.dropFirst(3).first?.fileName, "first-token-prefix.txt", "A prefix phrase ranks below exact words")
        XCTAssertEqual(Set(partial.dropFirst(4).prefix(2).map(\.fileName)), ["reordered.txt", "gapped.txt"],
                       "Both words, but not as a phrase")
        let partialHit = try XCTUnwrap(partial.first(where: { $0.fileName == "partial.txt" }))
        XCTAssertEqual(partialHit.matchRanges.map { (partialHit.segment.text as NSString).substring(with: $0) }, ["ikke medikamentelle"])

        let quoted = try await library.search(query: "\"ikke medika\"")
        XCTAssertTrue(quoted.isEmpty, "Quoted multiword queries remain exact")
        let unicode = try await library.search(query: "iki medika")
        let unicodeHit = try XCTUnwrap(unicode.first)
        XCTAssertEqual(unicodeHit.fileName, "unicode-partial.txt")
        XCTAssertEqual(unicodeHit.matchRanges.map { (unicodeText as NSString).substring(with: $0) }, ["İKİ MEDİKAMENTELLE"])
        XCTAssertEqual(unicodeHit.matchRanges.first?.length, "İKİ MEDİKAMENTELLE".utf16.count)
    }

    func testWhitespaceBetweenPhraseWordsMayBeNewlineTabOrNoBreakSpace() async throws {
        let root = dir.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let text = "ikke\nmedikamentalle\tikke\u{00A0}medikamentalle"
        try write("docs/whitespace.txt", text)
        let library = try library()
        try await refresh(library, roots: [root])

        let whitespaceHits = try await library.search(query: "ikke medikamentalle")
        let hit = try XCTUnwrap(whitespaceHits.first)
        XCTAssertEqual(hit.matchRanges.count, 2)
        XCTAssertEqual(hit.matchRanges.map { (text as NSString).substring(with: $0) }, ["ikke\nmedikamentalle", "ikke\u{00A0}medikamentalle"])
        XCTAssertEqual(hit.matchRanges.map(\.length), ["ikke\nmedikamentalle".utf16.count, "ikke\u{00A0}medikamentalle".utf16.count])
    }

    func testRepeatedWordsArePreservedAndEachPhraseOccurrenceIsHighlightedOnce() async throws {
        let root = dir.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let text = "ikke medikamentalle; arada başka kelimeler; ikke medikamentalle"
        try write("docs/repeated.txt", text)
        let library = try library()
        try await refresh(library, roots: [root])

        let repeatedHits = try await library.search(query: "ikke medikamentalle ikke medikamentalle")
        let repeated = try XCTUnwrap(repeatedHits.first)
        XCTAssertEqual(repeated.matchRanges.count, 4, "Separated occurrences are highlighted word by word, not as one phrase")
        let ordinaryHits = try await library.search(query: "ikke medikamentalle")
        let ordinary = try XCTUnwrap(ordinaryHits.first)
        XCTAssertEqual(ordinary.matchRanges.map { (text as NSString).substring(with: $0) }, ["ikke medikamentalle", "ikke medikamentalle"])
    }

    func testQuotedSingleWordIsExactWhileUnquotedSingleWordKeepsPrefixMatching() async throws {
        let root = dir.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try write("docs/exact.txt", "medikamentalle")
        try write("docs/prefix.txt", "medikamentaller")
        let library = try library()
        try await refresh(library, roots: [root])

        let unquoted = try await library.search(query: "medikamentalle")
        let quoted = try await library.search(query: "\"medikamentalle\"")
        XCTAssertEqual(fileNames(unquoted), ["exact.txt", "prefix.txt"])
        XCTAssertEqual(fileNames(quoted), ["exact.txt"])
    }

    func testQuotedPunctuationIsLiteral() async throws {
        let root = dir.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try write("docs/plain-hello.txt", "hello")
        try write("docs/hello-bang.txt", "Say hello! now")
        try write("docs/red-fox.txt", "red fox")
        try write("docs/wrapped-red-fox.txt", "before (red fox) after")
        let library = try library()
        try await refresh(library, roots: [root])

        let bang = try await library.search(query: "\"hello!\"")
        let wrapped = try await library.search(query: "\"(red fox)\"")
        XCTAssertEqual(fileNames(bang), ["hello-bang.txt"])
        XCTAssertEqual(fileNames(wrapped), ["wrapped-red-fox.txt"])
        let bangHit = try XCTUnwrap(bang.first)
        let wrappedHit = try XCTUnwrap(wrapped.first)
        XCTAssertEqual(bangHit.matchRanges.map { (bangHit.segment.text as NSString).substring(with: $0) }, ["hello!"])
        XCTAssertEqual(wrappedHit.matchRanges.map { (wrappedHit.segment.text as NSString).substring(with: $0) }, ["(red fox)"])
    }

    func testCaseDiacriticFoldingAndUTF16OffsetsIncludeEmojiAndComposedCharacters() async throws {
        let root = dir.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let text = "🧪 IŞIK İSTANBUL — e\u{301}cole phrase"
        try write("docs/unicode.txt", text)
        let library = try library()
        try await refresh(library, roots: [root])

        let lightHits = try await library.search(query: "isik istanbul")
        let light = try XCTUnwrap(lightHits.first)
        XCTAssertEqual(light.matchRanges.count, 1)
        XCTAssertEqual(light.matchRanges[0], NSRange(location: 3, length: "IŞIK İSTANBUL".utf16.count))
        XCTAssertEqual((text as NSString).substring(with: light.matchRanges[0]), "IŞIK İSTANBUL")

        let composedHits = try await library.search(query: "école phrase")
        let composed = try XCTUnwrap(composedHits.first)
        XCTAssertEqual(composed.matchRanges.count, 1)
        XCTAssertEqual((text as NSString).substring(with: composed.matchRanges[0]), "e\u{301}cole phrase")
    }

    func testQuotedInputCannotInjectFTSSyntax() async throws {
        let root = dir.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try write("docs/phrase.txt", "ikke medikamentalle")
        try write("docs/single.txt", "ikke")
        let library = try library()
        try await refresh(library, roots: [root])

        let injected = try await library.search(query: "\"ikke\" OR \"medikamentalle\"")
        XCTAssertTrue(injected.isEmpty)
    }

    func testPhraseFilteringHappensBeforeResultLimit() async throws {
        let root = dir.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for index in 0..<220 {
            try write("docs/a-\(String(format: "%03d", index)).txt", "ikke, medikamentalle")
        }
        try write("docs/z-true-match.txt", "ikke medikamentalle")
        let library = try library()
        try await refresh(library, roots: [root])

        let hits = try await library.search(query: "ikke medikamentalle", limit: 1)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.fileName, "z-true-match.txt")
    }

    func testAdjacentRepeatedWordsRankAboveSeparatedOccurrences() async throws {
        let root = dir.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try write("docs/adjacent.txt", "very very calm")
        try write("docs/separated.txt", "very calm very")
        let library = try library()
        try await refresh(library, roots: [root])

        let hits = try await library.search(query: "very very")
        XCTAssertEqual(hits.map(\.fileName), ["adjacent.txt", "separated.txt"])
        XCTAssertEqual(hits.first?.matchRanges.map { (hits[0].segment.text as NSString).substring(with: $0) }, ["very very"])
    }

    func testPunctuationSeparatorsRetainWhitespaceTolerance() async throws {
        try write("docs/match.txt", "before red,\n  fox after")
        try write("docs/space-only.txt", "red fox")
        let library = try library()
        try await refresh(library, roots: [dir.appendingPathComponent("docs")])
        let hits = try await library.search(query: "red, fox")
        XCTAssertEqual(hits.map(\.fileName), ["match.txt", "space-only.txt"])
        let hit = try XCTUnwrap(hits.first)
        XCTAssertEqual(hit.matchRanges.map { (hit.segment.text as NSString).substring(with: $0) }, ["red,\n  fox"])
    }
}
