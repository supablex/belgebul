import Foundation

public struct OCRRegion: Codable, Sendable {
    public var location: Int
    public var length: Int
    /// Vision normalized lower-left coordinates, within PDF media box.
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public init(location: Int, length: Int, x: Double, y: Double, width: Double, height: Double) {
        self.location = location; self.length = length; self.x = x; self.y = y; self.width = width; self.height = height
    }
}

public struct DocumentSegment: Codable, Sendable {
    public var ordinal: Int
    public var pageIndex: Int?
    public var slideIndex: Int?
    public var text: String
    public var ocrRegions: [OCRRegion]
    public init(ordinal: Int, pageIndex: Int? = nil, text: String, ocrRegions: [OCRRegion] = [], slideIndex: Int? = nil) {
        self.ordinal = ordinal; self.pageIndex = pageIndex; self.slideIndex = slideIndex; self.text = text; self.ocrRegions = ocrRegions
    }
}

public struct ExtractedDocument: Sendable {
    public var segments: [DocumentSegment]
    public var warnings: [String]
    /// The complete extracted text before search-oriented segment overlap is applied.
    /// When present, this is also the preferred source for document previews.
    public var fullText: String?
    public init(segments: [DocumentSegment], warnings: [String] = [], fullText: String? = nil) {
        self.segments = segments; self.warnings = warnings; self.fullText = fullText
    }
}

public enum SearchHitKind: Sendable, Equatable {
    case content
    case fileName
}

public struct SearchHit: Identifiable, Sendable {
    public var id: String
    public var url: URL
    public var segment: DocumentSegment
    public var snippet: String
    public var matchRanges: [NSRange]
    public var kind: SearchHitKind
    /// Query words that do not occur anywhere in the document.
    public var missingTerms: [String]
    public var fileName: String { url.lastPathComponent }
    public init(id: String, url: URL, segment: DocumentSegment, snippet: String, matchRanges: [NSRange], kind: SearchHitKind = .content, missingTerms: [String] = []) {
        self.id = id; self.url = url; self.segment = segment; self.snippet = snippet; self.matchRanges = matchRanges; self.kind = kind; self.missingTerms = missingTerms
    }
}

public struct ScanIssue: Identifiable, Sendable {
    public var id: String { path + message }
    public var path: String
    public var message: String
    public init(path: String, message: String) { self.path = path; self.message = message }
}

public struct IndexProgress: Sendable {
    public var scanned: Int
    public var indexed: Int
    public var skipped: Int
    public var currentFile: String
    public init(scanned: Int = 0, indexed: Int = 0, skipped: Int = 0, currentFile: String = "") {
        self.scanned = scanned; self.indexed = indexed; self.skipped = skipped; self.currentFile = currentFile
    }
}

public struct IndexSummary: Sendable {
    public var indexed: Int
    public var skipped: Int
    public var issues: [ScanIssue]
    public var cancelled: Bool
    public init(indexed: Int, skipped: Int, issues: [ScanIssue], cancelled: Bool = false) {
        self.indexed = indexed; self.skipped = skipped; self.issues = issues; self.cancelled = cancelled
    }
}

public struct LibraryStats: Sendable {
    public var documents: Int
    public var segments: Int
    public init(documents: Int, segments: Int) { self.documents = documents; self.segments = segments }
}
