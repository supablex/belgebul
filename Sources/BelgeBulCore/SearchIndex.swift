import Foundation
import CSQLite

private struct DatabaseError: LocalizedError {
    let message: String
    var errorDescription: String? { "Arama dizini: \(message)" }
}
private final class Database: @unchecked Sendable {
    var handle: OpaquePointer?
    init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let error = failure(); sqlite3_close(handle); throw error
        }
        sqlite3_busy_timeout(handle, 5_000)
        try execute("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;")
        try execute("CREATE TABLE IF NOT EXISTS documents(id INTEGER PRIMARY KEY,path TEXT NOT NULL UNIQUE,mtime REAL NOT NULL,size INTEGER NOT NULL,version TEXT NOT NULL,warnings TEXT NOT NULL DEFAULT '[]');")
        try execute("CREATE TABLE IF NOT EXISTS segments(id INTEGER PRIMARY KEY,document_id INTEGER NOT NULL REFERENCES documents(id) ON DELETE CASCADE,ordinal INTEGER NOT NULL,page_index INTEGER,slide_index INTEGER,text TEXT NOT NULL,normalized TEXT NOT NULL,ocr TEXT NOT NULL);")
        let documentColumns = try statement("PRAGMA table_info(documents)")
        var hasWarnings = false
        while sqlite3_step(documentColumns) == SQLITE_ROW { if string(documentColumns, 1) == "warnings" { hasWarnings = true } }
        sqlite3_finalize(documentColumns)
        if !hasWarnings { try execute("ALTER TABLE documents ADD COLUMN warnings TEXT NOT NULL DEFAULT '[]'") }
        let columns = try statement("PRAGMA table_info(segments)")
        var hasSlide = false
        while sqlite3_step(columns) == SQLITE_ROW { if string(columns, 1) == "slide_index" { hasSlide = true } }
        sqlite3_finalize(columns)
        if !hasSlide { try execute("ALTER TABLE segments ADD COLUMN slide_index INTEGER") }
        try execute("CREATE VIRTUAL TABLE IF NOT EXISTS segments_fts USING fts5(normalized,content='segments',content_rowid='id',tokenize='unicode61 remove_diacritics 0');")
        try execute("CREATE TRIGGER IF NOT EXISTS segments_ai AFTER INSERT ON segments BEGIN INSERT INTO segments_fts(rowid,normalized) VALUES(new.id,new.normalized); END;")
        try execute("CREATE TRIGGER IF NOT EXISTS segments_ad AFTER DELETE ON segments BEGIN INSERT INTO segments_fts(segments_fts,rowid,normalized) VALUES('delete',old.id,old.normalized); END;")
    }
    deinit { sqlite3_close(handle) }
    func failure() -> DatabaseError { DatabaseError(message: String(cString: sqlite3_errmsg(handle))) }
    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }
    func statement(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw failure() }
        return stmt
    }
    func bind(_ text: String, to stmt: OpaquePointer, at position: Int32) {
        sqlite3_bind_text(stmt, position, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
    func done(_ stmt: OpaquePointer) throws { guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure() } }
    func string(_ stmt: OpaquePointer, _ column: Int32) -> String {
        guard let value = sqlite3_column_text(stmt, column) else { return "" }
        return String(cString: value)
    }
}

private struct Discovery: Sendable {
    var files: [URL] = []
    var completeRoots: [URL] = []
    var seen = Set<String>()
    var issues: [ScanIssue] = []
}

public actor DocumentLibrary {
    private let database: Database
    private let databaseURL: URL
    private var generation = 0
    public init(databaseURL: URL) throws {
        self.databaseURL = databaseURL.standardizedFileURL
        self.database = try Database(url: databaseURL)
    }
    private static func contains(_ path: String, root: URL) -> Bool {
        let base = root.standardizedFileURL.path
        return path == base || path.hasPrefix(base == "/" ? "/" : base + "/")
    }
    private static func discover(roots: [URL], excluding: URL) throws -> Discovery {
        var result = Discovery()
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey, .isReadableKey, .isRegularFileKey]
        for root in roots {
            try Task.checkCancellation()
            var directory: ObjCBool = false
            guard manager.fileExists(atPath: root.path, isDirectory: &directory), directory.boolValue, manager.isReadableFile(atPath: root.path) else {
                result.issues.append(ScanIssue(path: root.path, message: "Klasör bulunamadı veya okuma izni yok.")); continue
            }
            var complete = true
            guard let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, error in
                complete = false
                if result.issues.count < 100 { result.issues.append(ScanIssue(path: url.path, message: error.localizedDescription)) }
                return true
            }) else { result.issues.append(ScanIssue(path: root.path, message: "Klasör taranamadı.")); continue }
            for case let url as URL in enumerator {
                try Task.checkCancellation()
                let properties: URLResourceValues
                do { properties = try url.resourceValues(forKeys: keys) }
                catch {
                    complete = false
                    if result.issues.count < 100 { result.issues.append(ScanIssue(path: url.path, message: error.localizedDescription)) }
                    continue
                }
                if properties.isSymbolicLink == true || properties.isPackage == true || properties.isHidden == true {
                    enumerator.skipDescendants(); continue
                }
                if properties.isDirectory == true { continue }
                guard properties.isRegularFile == true,
                      DocumentExtractor.supportedExtensions.contains(url.pathExtension.lowercased()),
                      url.standardizedFileURL != excluding else { continue }
                let path = url.standardizedFileURL.path
                guard result.seen.insert(path).inserted else { continue }
                result.files.append(url.standardizedFileURL)
            }
            if complete { result.completeRoots.append(root) }
        }
        return result
    }
    public func refresh(roots: [URL], useOCR: Bool, progress: @escaping @Sendable (IndexProgress) -> Void) async throws -> IndexSummary {
        generation += 1
        let epoch = generation
        let roots = Array(Set(roots.filter(\.isFileURL).map(\.standardizedFileURL)))
        let excluded = databaseURL
        let discovery = Task.detached(priority: .utility) { try Self.discover(roots: roots, excluding: excluded) }
        let found: Discovery
        do {
            found = try await withTaskCancellationHandler(operation: { try await discovery.value }, onCancel: { discovery.cancel() })
        } catch is CancellationError { return IndexSummary(indexed: 0, skipped: 0, issues: [], cancelled: true) }
        var issues = Array(found.issues.prefix(100))
        var indexed = 0, skipped = 0, scanned = 0
        func addIssue(_ url: URL, _ message: String) { if issues.count < 100 { issues.append(ScanIssue(path: url.path, message: message)) } }
        for url in found.files {
            guard !Task.isCancelled, epoch == generation else { return IndexSummary(indexed: indexed, skipped: skipped, issues: issues, cancelled: true) }
            scanned += 1
            progress(IndexProgress(scanned: scanned, indexed: indexed, skipped: skipped, currentFile: url.lastPathComponent))
            do {
                let attributes = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                let mtime = attributes.contentModificationDate?.timeIntervalSince1970 ?? 0
                let size = Int64(attributes.fileSize ?? 0)
                // Formats whose extracted text changed (tables, PowerPoint notes) are re-read once.
                let format = ["docx": 5, "odt": 5, "pptx": 5][url.pathExtension.lowercased()] ?? 4
                let version = "\(format)-" + (useOCR ? "ocr" : "text")
                if try isCurrent(path: url.path, mtime: mtime, size: size, version: version) {
                    indexed += 1
                    for warning in try cachedWarnings(path: url.path) { addIssue(url, warning) }
                    continue
                }
                let extracted = try await DocumentExtractor.extract(url: url, useOCR: useOCR)
                guard !Task.isCancelled, epoch == generation else { return IndexSummary(indexed: indexed, skipped: skipped, issues: issues, cancelled: true) }
                let after = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                guard after.contentModificationDate?.timeIntervalSince1970 == attributes.contentModificationDate?.timeIntervalSince1970,
                      after.fileSize == attributes.fileSize else { throw DatabaseError(message: "Belge tarama sırasında değişti; yeniden tarayın.") }
                try replace(path: url.path, mtime: mtime, size: size, version: version, extracted: extracted)
                indexed += 1
                for warning in extracted.warnings { addIssue(url, warning) }
            } catch {
                guard !Task.isCancelled, epoch == generation, !(error is CancellationError) else { return IndexSummary(indexed: indexed, skipped: skipped, issues: issues, cancelled: true) }
                skipped += 1
                addIssue(url, error.localizedDescription)
                try remove(path: url.path)
            }
            progress(IndexProgress(scanned: scanned, indexed: indexed, skipped: skipped, currentFile: url.lastPathComponent))
        }
        guard !Task.isCancelled, epoch == generation else { return IndexSummary(indexed: indexed, skipped: skipped, issues: issues, cancelled: true) }
        for path in try indexedPaths() where found.completeRoots.contains(where: { Self.contains(path, root: $0) }) && !found.seen.contains(path) {
            try remove(path: path)
        }
        // Removed roots are explicitly purged by removeDocuments; an unreadable scan never destroys their index.
        progress(IndexProgress(scanned: scanned, indexed: indexed, skipped: skipped))
        return IndexSummary(indexed: indexed, skipped: skipped, issues: issues)
    }
    private func isCurrent(path: String, mtime: Double, size: Int64, version: String) throws -> Bool {
        let stmt = try database.statement("SELECT mtime,size,version FROM documents WHERE path=?")
        defer { sqlite3_finalize(stmt) }; database.bind(path, to: stmt, at: 1)
        return sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_double(stmt, 0) == mtime && sqlite3_column_int64(stmt, 1) == size && database.string(stmt, 2) == version
    }
    private func cachedWarnings(path: String) throws -> [String] {
        let stmt = try database.statement("SELECT warnings FROM documents WHERE path=?")
        defer { sqlite3_finalize(stmt) }; database.bind(path, to: stmt, at: 1)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return [] }
        return try JSONDecoder().decode([String].self, from: Data(database.string(stmt, 0).utf8))
    }
    private func replace(path: String, mtime: Double, size: Int64, version: String, extracted: ExtractedDocument) throws {
        try database.execute("BEGIN IMMEDIATE")
        defer { if sqlite3_get_autocommit(database.handle) == 0 { try? database.execute("ROLLBACK") } }
        try remove(path: path)
        let doc = try database.statement("INSERT INTO documents(path,mtime,size,version,warnings) VALUES(?,?,?,?,?)")
        defer { sqlite3_finalize(doc) }
        database.bind(path, to: doc, at: 1); sqlite3_bind_double(doc, 2, mtime); sqlite3_bind_int64(doc, 3, size); database.bind(version, to: doc, at: 4)
        database.bind(String(decoding: try JSONEncoder().encode(extracted.warnings), as: UTF8.self), to: doc, at: 5)
        try database.done(doc)
        let id = sqlite3_last_insert_rowid(database.handle)
        let stmt = try database.statement("INSERT INTO segments(document_id,ordinal,page_index,text,normalized,ocr,slide_index) VALUES(?,?,?,?,?,?,?)")
        defer { sqlite3_finalize(stmt) }
        for segment in extracted.segments {
            sqlite3_reset(stmt); sqlite3_clear_bindings(stmt)
            sqlite3_bind_int64(stmt, 1, id); sqlite3_bind_int(stmt, 2, Int32(segment.ordinal))
            if let page = segment.pageIndex { sqlite3_bind_int(stmt, 3, Int32(page)) } else { sqlite3_bind_null(stmt, 3) }
            database.bind(segment.text, to: stmt, at: 4)
            database.bind(TextMatcher.normalized(segment.text), to: stmt, at: 5)
            database.bind(String(decoding: try JSONEncoder().encode(segment.ocrRegions), as: UTF8.self), to: stmt, at: 6)
            if let slide = segment.slideIndex { sqlite3_bind_int(stmt, 7, Int32(slide)) } else { sqlite3_bind_null(stmt, 7) }
            try database.done(stmt)
        }
        try database.execute("COMMIT")
    }
    private func remove(path: String) throws {
        let stmt = try database.statement("DELETE FROM documents WHERE path=?")
        defer { sqlite3_finalize(stmt) }; database.bind(path, to: stmt, at: 1); try database.done(stmt)
    }
    private func indexedPaths() throws -> [String] {
        let stmt = try database.statement("SELECT path FROM documents")
        defer { sqlite3_finalize(stmt) }
        var paths: [String] = []
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { return paths }
            guard step == SQLITE_ROW else { throw database.failure() }
            paths.append(database.string(stmt, 0))
        }
    }
    public func search(query: String, limit: Int = 200) throws -> [SearchHit] {
        try Task.checkCancellation()
        let words = TextMatcher.words(query)
        guard !words.isEmpty, limit > 0 else { return [] }
        guard words.count <= 32, query.utf16.count <= 2_000 else { throw DatabaseError(message: "Lütfen daha kısa bir arama yazın (en fazla 32 sözcük).") }
        let match = TextMatcher.ftsQuery(query)
        // Sorting common matches can take time before the first row is ready.
        sqlite3_progress_handler(database.handle, 1_000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        defer { sqlite3_progress_handler(database.handle, 0, nil, nil) }
        if TextMatcher.isRelevanceQuery(query) { return try relevanceSearch(query: query, limit: min(limit, 1000)) }
        // The FTS phrase is only a candidate filter. TextMatcher verifies the
        // original separators and returns the single range for the phrase.
        let stmt = try database.statement("SELECT d.path,s.ordinal,s.page_index,s.text,s.ocr,s.slide_index FROM segments_fts JOIN segments s ON s.id=segments_fts.rowid JOIN documents d ON d.id=s.document_id WHERE segments_fts MATCH ? ORDER BY bm25(segments_fts),d.path,s.ordinal")
        defer { sqlite3_finalize(stmt) }; database.bind(match, to: stmt, at: 1)
        var hits: [SearchHit] = []
        while true {
            try Task.checkCancellation()
            let step = sqlite3_step(stmt)
            try Task.checkCancellation()
            if step == SQLITE_DONE { return hits }
            guard step == SQLITE_ROW else { throw database.failure() }
            let path = database.string(stmt, 0), text = database.string(stmt, 3)
            let ordinal = Int(sqlite3_column_int(stmt, 1))
            let page = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, 2))
            let ocr = try JSONDecoder().decode([OCRRegion].self, from: Data(database.string(stmt, 4).utf8))
            let ranges = TextMatcher.ranges(in: text, query: query)
            guard !ranges.isEmpty else { continue }
            let snippet = Self.snippet(text, around: ranges.first?.location ?? 0)
            hits.append(SearchHit(id: path + "#\(ordinal)", url: URL(fileURLWithPath: path), segment: DocumentSegment(ordinal: ordinal, pageIndex: page, text: text, ocrRegions: ocr, slideIndex: sqlite3_column_type(stmt, 5) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, 5))), snippet: snippet, matchRanges: ranges))
            if hits.count >= min(limit, 1000) { return hits }
        }
    }

    private static func snippet(_ text: String, around anchor: Int) -> String {
        let source = text as NSString
        let location = min(max(0, anchor - 70), source.length)
        let length = min(240, source.length - location)
        let snippetRange = source.rangeOfComposedCharacterSequences(for: NSRange(location: location, length: length))
        return (location > 0 ? "…" : "") + source.substring(with: snippetRange).replacingOccurrences(of: "\n", with: " ") + (NSMaxRange(snippetRange) < source.length ? "…" : "")
    }

    private func segmentDocuments(matching match: String) throws -> [Int64: Int64] {
        let stmt = try database.statement("SELECT s.id,s.document_id FROM segments_fts JOIN segments s ON s.id=segments_fts.rowid WHERE segments_fts MATCH ?")
        defer { sqlite3_finalize(stmt) }; database.bind(match, to: stmt, at: 1)
        var result: [Int64: Int64] = [:]
        while true {
            let step = sqlite3_step(stmt)
            try Task.checkCancellation()
            if step == SQLITE_DONE { return result }
            guard step == SQLITE_ROW else { throw database.failure() }
            result[sqlite3_column_int64(stmt, 0)] = sqlite3_column_int64(stmt, 1)
        }
    }

    /// Google-like ranking for unquoted multiword queries: words may appear anywhere in a
    /// document. Documents containing every word come first, then those with the rarest
    /// words; adjacent phrases, words close together and words sharing a page rank higher.
    private func relevanceSearch(query: String, limit: Int) throws -> [SearchHit] {
        let terms = TextMatcher.relevanceTerms(query), sequence = TextMatcher.relevanceSequence(query)
        let separators = TextMatcher.relevanceSeparators(query)
        let fullMask: UInt64 = (1 << UInt64(terms.count)) - 1
        var segmentMask: [Int64: UInt64] = [:], documentMask: [Int64: UInt64] = [:], documentSegments: [Int64: [Int64]] = [:]
        var documentFrequency = Array(repeating: 0, count: terms.count)
        for (index, term) in terms.enumerated() {
            var documents = Set<Int64>()
            for (segment, document) in try segmentDocuments(matching: TextMatcher.ftsTerm(term)) {
                if segmentMask[segment] == nil { documentSegments[document, default: []].append(segment) }
                segmentMask[segment, default: 0] |= 1 << UInt64(index)
                documentMask[document, default: 0] |= 1 << UInt64(index)
                documents.insert(document)
            }
            documentFrequency[index] = documents.count
        }
        guard !documentMask.isEmpty else { return [] }
        let total = Double(try stats().documents)
        let weights = documentFrequency.map { df in df == 0 ? 0 : log(1 + (total - Double(df) + 0.5) / (Double(df) + 0.5)) }
        let totalWeight = max(weights.reduce(0, +), .leastNormalMagnitude)
        func weight(_ mask: UInt64) -> Double {
            terms.indices.reduce(0) { mask & (1 << UInt64($1)) != 0 ? $0 + weights[$1] : $0 }
        }
        // Segments holding the phrase or all words close together are analysed first.
        var boosted = Set(try segmentDocuments(matching: TextMatcher.ftsQuery(query)).keys)
        if terms.count >= 2 {
            boosted.formUnion(try segmentDocuments(matching: "NEAR(" + terms.map(TextMatcher.ftsTerm).joined(separator: " ") + ", 12)").keys)
        }
        func segmentOrder(_ a: Int64, _ b: Int64) -> Bool {
            let ab = boosted.contains(a), bb = boosted.contains(b)
            if ab != bb { return ab }
            let aw = weight(segmentMask[a] ?? 0), bw = weight(segmentMask[b] ?? 0)
            return aw != bw ? aw > bw : a < b
        }
        struct Candidate { let document: Int64; let segments: [Int64]; let complete: Bool; let boosted: Bool; let coverage: Double; let best: Double }
        var candidates = documentSegments.map { document, segments -> Candidate in
            let mask = documentMask[document] ?? 0
            return Candidate(document: document, segments: Array(segments.sorted(by: segmentOrder).prefix(6)), complete: mask == fullMask,
                             boosted: segments.contains(where: boosted.contains), coverage: weight(mask),
                             best: segments.map { weight(segmentMask[$0] ?? 0) }.max() ?? 0)
        }
        candidates.sort {
            if $0.complete != $1.complete { return $0.complete }
            if $0.boosted != $1.boosted { return $0.boosted }
            if $0.coverage != $1.coverage { return $0.coverage > $1.coverage }
            if $0.best != $1.best { return $0.best > $1.best }
            return $0.document < $1.document
        }
        candidates = Array(candidates.prefix(max(limit * 2, 400)))

        func score(_ stats: TextMatcher.TermStats) -> Double {
            let coverage = weight(stats.matchedMask) / totalWeight
            let exact = weight(stats.exactMask) / totalWeight
            let proximity = stats.windowSpan.map { 1 / (1 + Double(max(0, $0 - stats.matchedMask.nonzeroBitCount)) / 8) } ?? 0
            let frequency = terms.indices.reduce(0.0) { $0 + weights[$1] * log(1 + Double(stats.counts[$1])) } / totalWeight
            return 100 * coverage + (stats.phraseStarts.isEmpty ? 0 : 40) + (stats.strictPhrase ? 10 : 0) + 25 * proximity + 10 * exact + 5 * min(frequency, 3)
        }
        let normalizedText = try database.statement("SELECT normalized FROM segments WHERE id=?")
        defer { sqlite3_finalize(normalizedText) }
        struct Scored { let segment: Int64; let mask: UInt64; let score: Double }
        struct RankedDocument { let candidate: Candidate; let segments: [Scored]; let score: Double }
        var ranked: [RankedDocument] = []
        for candidate in candidates {
            var scored: [Scored] = []
            for segment in candidate.segments {
                try Task.checkCancellation()
                sqlite3_reset(normalizedText); sqlite3_bind_int64(normalizedText, 1, segment)
                guard sqlite3_step(normalizedText) == SQLITE_ROW else { continue }
                let stats = TextMatcher.scoringStats(normalizedText: database.string(normalizedText, 0), terms: terms, sequence: sequence, separators: separators)
                guard stats.matchedMask != 0 else { continue }
                scored.append(Scored(segment: segment, mask: stats.matchedMask, score: score(stats)))
            }
            guard !scored.isEmpty else { continue }
            scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.segment < $1.segment }
            let documentScore = 100 * candidate.coverage / totalWeight + 0.6 * scored[0].score + 0.1 * (scored.count > 1 ? scored[1].score : 0)
            ranked.append(RankedDocument(candidate: candidate, segments: scored, score: documentScore))
        }
        ranked.sort {
            if $0.candidate.complete != $1.candidate.complete { return $0.candidate.complete }
            return $0.score != $1.score ? $0.score > $1.score : $0.candidate.document < $1.candidate.document
        }

        let row = try database.statement("SELECT d.path,s.ordinal,s.page_index,s.text,s.ocr,s.slide_index FROM segments s JOIN documents d ON d.id=s.document_id WHERE s.id=?")
        defer { sqlite3_finalize(row) }
        var hits: [SearchHit] = []
        for document in ranked {
            // Up to three sections per document: the best one, then ones showing words not yet
            // shown or containing every word the document has.
            let found = documentMask[document.candidate.document] ?? 0
            var remaining = Array(document.segments.dropFirst()), chosen = [document.segments[0]], shown = document.segments[0].mask
            while chosen.count < 3, let next = remaining.firstIndex(where: { $0.mask & ~shown != 0 }) ?? remaining.firstIndex(where: { $0.mask == found }) {
                chosen.append(remaining[next]); shown |= remaining[next].mask; remaining.remove(at: next)
            }
            let missing = terms.enumerated().filter { found & (1 << UInt64($0.offset)) == 0 }.map(\.element.value)
            for segment in chosen {
                try Task.checkCancellation()
                sqlite3_reset(row); sqlite3_bind_int64(row, 1, segment.segment)
                guard sqlite3_step(row) == SQLITE_ROW else { continue }
                let path = database.string(row, 0), text = database.string(row, 3)
                let ordinal = Int(sqlite3_column_int(row, 1))
                let page = sqlite3_column_type(row, 2) == SQLITE_NULL ? nil : Int(sqlite3_column_int(row, 2))
                let slide = sqlite3_column_type(row, 5) == SQLITE_NULL ? nil : Int(sqlite3_column_int(row, 5))
                let ocr = try JSONDecoder().decode([OCRRegion].self, from: Data(database.string(row, 4).utf8))
                let match = TextMatcher.relevanceMatch(in: text, terms: terms, sequence: sequence)
                guard !match.ranges.isEmpty else { continue }
                hits.append(SearchHit(id: path + "#\(ordinal)", url: URL(fileURLWithPath: path),
                                      segment: DocumentSegment(ordinal: ordinal, pageIndex: page, text: text, ocrRegions: ocr, slideIndex: slide),
                                      snippet: Self.snippet(text, around: match.anchor), matchRanges: match.ranges, missingTerms: missing))
                if hits.count >= limit { return hits }
            }
        }
        return hits
    }

    /// Searches indexed document basenames using a normalized literal substring.
    /// This deliberately bypasses FTS so punctuation and wildcard characters in
    /// a filename query retain their literal meaning.
    public func searchFiles(query: String, limit: Int = 200) throws -> [SearchHit] {
        try Task.checkCancellation()
        guard limit > 0 else { return [] }
        guard query.utf16.count <= 2_000 else {
            throw DatabaseError(message: "Lütfen daha kısa bir arama yazın (en fazla 2000 karakter).")
        }
        var value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count >= 2, let first = value.first, let last = value.last,
           (first == "\"" && last == "\"") || (first == "“" && last == "”") {
            value.removeFirst(); value.removeLast()
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let needle = TextMatcher.normalized(value)
        guard !needle.isEmpty else { return [] }
        let stmt = try database.statement("SELECT path FROM documents ORDER BY path")
        defer { sqlite3_finalize(stmt) }
        var hits: [SearchHit] = []
        while true {
            try Task.checkCancellation()
            let step = sqlite3_step(stmt)
            try Task.checkCancellation()
            if step == SQLITE_DONE { return hits }
            guard step == SQLITE_ROW else { throw database.failure() }
            let path = database.string(stmt, 0)
            let url = URL(fileURLWithPath: path)
            guard TextMatcher.normalized(url.lastPathComponent).contains(needle) else { continue }
            let segment = DocumentSegment(ordinal: 0, text: "")
            hits.append(SearchHit(id: "file:" + path, url: url, segment: segment,
                                  snippet: url.deletingLastPathComponent().path,
                                  matchRanges: [], kind: .fileName))
            if hits.count >= limit { return hits }
        }
    }
    public func removeDocuments(outside roots: [URL]) throws {
        generation += 1
        for path in try indexedPaths() where !roots.contains(where: { Self.contains(path, root: $0) }) { try remove(path: path) }
        try database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }
    /// Indexed documents, most recently modified first.
    public func documentURLs() throws -> [URL] {
        let stmt = try database.statement("SELECT path FROM documents ORDER BY mtime DESC")
        defer { sqlite3_finalize(stmt) }
        var urls: [URL] = []
        while sqlite3_step(stmt) == SQLITE_ROW { urls.append(URL(fileURLWithPath: database.string(stmt, 0))) }
        return urls
    }
    public func stats() throws -> LibraryStats {
        let stmt = try database.statement("SELECT (SELECT count(*) FROM documents),(SELECT count(*) FROM segments)")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw database.failure() }
        return LibraryStats(documents: Int(sqlite3_column_int(stmt, 0)), segments: Int(sqlite3_column_int(stmt, 1)))
    }
}
