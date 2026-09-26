import SwiftUI
import PDFKit
import BelgeBulCore

/// A rendered original-layout PDF with the search highlights of one hit.
final class RenderedPreview: @unchecked Sendable {
    let document: PDFDocument
    let selections: [PDFSelection]
    let start: Int
    let targetPage: Int
    init(document: PDFDocument, selections: [PDFSelection] = [], start: Int = 0, targetPage: Int = 0) {
        self.document = document; self.selections = selections; self.start = start; self.targetPage = targetPage
    }

    /// Page texts per rendered PDF; cache files are named by document version, so the path is a safe key.
    private static let pageTextCache: NSCache<NSString, NSArray> = { let cache = NSCache<NSString, NSArray>(); cache.countLimit = 30; return cache }()

    static func load(url: URL, hit: SearchHit?) async throws -> RenderedPreview {
        let pdfURL = try await OriginalRenderer.shared.pdf(for: url)
        try Task.checkCancellation()
        return try await Task.detached(priority: .userInitiated) {
            guard let document = PDFDocument(url: pdfURL) else { throw OriginalRenderer.Failure.failed }
            guard let hit else { return RenderedPreview(document: document) }
            let pageTexts: [String]
            if let cached = pageTextCache.object(forKey: pdfURL.path as NSString) as? [String], cached.count == document.pageCount {
                pageTexts = cached
            } else {
                pageTexts = (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
                pageTextCache.setObject(pageTexts as NSArray, forKey: pdfURL.path as NSString)
            }
            return highlights(in: document, pageTexts: pageTexts, for: hit)
        }.value
    }

    private static func highlights(in document: PDFDocument, pageTexts: [String], for hit: SearchHit) -> RenderedPreview {
        let segment = hit.segment.text as NSString
        var needles: [String] = []
        for range in hit.matchRanges where NSMaxRange(range) <= segment.length {
            let value = segment.substring(with: range).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if !value.isEmpty, !needles.contains(where: { $0.compare(value, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
                needles.append(value)
            }
        }
        let target = TextMatcher.bestPage(pageTexts: pageTexts, segmentText: hit.segment.text, anchor: hit.matchRanges.first ?? NSRange(location: 0, length: 0),
                                          hint: hit.segment.slideIndex) ?? 0
        var selections: [PDFSelection] = [], selectionPages: [Int] = []
        for index in pageTexts.indices where selections.count < 3_000 {
            guard let page = document.page(at: index) else { continue }
            let text = pageTexts[index] as NSString
            var ranges: [NSRange] = []
            for needle in needles {
                var found = occurrences(of: needle, in: text)
                // A phrase broken by a line or column break is highlighted word by word.
                if found.isEmpty, needle.contains(" ") {
                    found = needle.split(separator: " ").filter { $0.count >= 2 }.flatMap { occurrences(of: String($0), in: text) }
                }
                ranges += found
            }
            ranges.sort { $0.location != $1.location ? $0.location < $1.location : $0.length > $1.length }
            var end = 0
            for range in ranges where range.location >= end {
                guard let selection = page.selection(for: range) else { continue }
                selections.append(selection); selectionPages.append(index)
                end = NSMaxRange(range)
            }
        }
        let start = selectionPages.firstIndex { $0 >= target } ?? max(0, selections.count - 1)
        return RenderedPreview(document: document, selections: selections, start: start, targetPage: target)
    }

    /// Case- and accent-insensitive occurrences that start at a word boundary.
    private static func occurrences(of needle: String, in text: NSString) -> [NSRange] {
        var result: [NSRange] = []
        var search = NSRange(location: 0, length: text.length)
        while search.length > 0 {
            let found = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], range: search)
            guard found.location != NSNotFound else { break }
            let previous = found.location > 0 ? text.substring(with: text.rangeOfComposedCharacterSequence(at: found.location - 1)) : " "
            if !(previous.first?.isLetter == true || previous.first?.isNumber == true) { result.append(found) }
            let next = NSMaxRange(found)
            search = NSRange(location: next, length: text.length - next)
        }
        return result
    }
}

/// Shows the document as it looks in Word, Writer or PowerPoint, falling back to the text preview.
struct OriginalPreview<Fallback: View>: View {
    let url: URL
    let hit: SearchHit?
    @Binding var activeMatch: Int
    @Binding var matchCount: Int?
    @ViewBuilder let fallback: () -> Fallback
    @State private var preview: RenderedPreview?
    @State private var failure: String?

    var body: some View {
        Group {
            if let preview {
                RenderedPDFView(preview: preview, activeMatch: activeMatch)
            } else if let failure {
                VStack(spacing: 0) {
                    Label(failure + " Metin önizlemesi gösteriliyor.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary).padding(8)
                    fallback()
                }
            } else {
                ProgressView("Özgün görünüm hazırlanıyor…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: (hit?.id ?? "file") + url.path) {
            preview = nil; failure = nil
            do {
                let loaded = try await RenderedPreview.load(url: url, hit: hit)
                guard !Task.isCancelled else { return }
                if hit != nil { matchCount = loaded.selections.count; activeMatch = loaded.start }
                preview = loaded
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                matchCount = nil; failure = error.localizedDescription
            }
        }
    }
}

struct RenderedPDFView: NSViewRepresentable {
    let preview: RenderedPreview
    let activeMatch: Int
    final class Coordinator { var document: PDFDocument?; var active: Int?; }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView(); view.autoScales = true; view.displayMode = .singlePageContinuous; view.displayDirection = .vertical; view.backgroundColor = .controlBackgroundColor
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.document !== preview.document {
            view.document = preview.document; coordinator.document = preview.document; coordinator.active = nil
        }
        guard coordinator.active != activeMatch else { return }
        coordinator.active = activeMatch
        let selections = preview.selections
        for (index, selection) in selections.enumerated() {
            selection.color = index == activeMatch ? NSColor.systemOrange.withAlphaComponent(0.6) : NSColor.systemYellow.withAlphaComponent(0.55)
        }
        view.highlightedSelections = selections
        let targetPage = preview.targetPage
        // Wait for the first layout so the scroll position sticks.
        DispatchQueue.main.async {
            if selections.indices.contains(activeMatch), let page = selections[activeMatch].pages.first {
                view.go(to: selections[activeMatch].bounds(for: page).insetBy(dx: -40, dy: -160), on: page)
            } else if let page = preview.document.page(at: targetPage) {
                view.go(to: page)
            }
        }
    }
}
