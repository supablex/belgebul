import Foundation
import Darwin
#if canImport(PDFKit)
import PDFKit
#endif
#if canImport(Vision)
import Vision
import CoreGraphics
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif
#if canImport(AppKit)
import AppKit
#endif

public enum DocumentExtractor {
    public static let supportedExtensions: Set<String> = ["pdf", "pptx", "ppt", "docx", "odt", "txt", "md", "markdown", "rtf", "html", "htm", "doc"]

    public enum ExtractionError: LocalizedError, Sendable {
        case unsupported(String), unreadable(String), cancelled, empty(String), conversion(String)
        public var errorDescription: String? {
            switch self {
            case .unsupported(let s): return "Desteklenmeyen belge biçimi: \(s)"
            case .unreadable(let s): return "Belge okunamadı: \(s)"
            case .cancelled: return "Belge çıkarma iptal edildi."
            case .empty(let s): return "Belgede çıkarılabilir metin bulunamadı: \(s)"
            case .conversion(let s): return "Belge dönüştürülemedi: \(s)"
            }
        }
    }

    private static let maxChunkUTF16 = 8_000

    public static func extract(url: URL, useOCR: Bool) async throws -> ExtractedDocument {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .utility) { try extractBlocking(url: url, useOCR: useOCR) }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }

    /// Returns the complete extracted document text for preview purposes.
    /// Search segments may overlap at their boundaries, so they are only used
    /// as a fallback when an extractor cannot provide complete text directly.
    public static func previewText(url: URL) async throws -> String {
        let extracted = try await extract(url: url, useOCR: false)
        try Task.checkCancellation()
        if let fullText = extracted.fullText { return fullText }
        let ext = url.pathExtension.lowercased()
        if ext == "pptx" {
            return extracted.segments.reduce(into: String()) { result, segment in
                if !result.isEmpty { result += "\n" }
                result += "Slayt \((segment.slideIndex ?? 0) + 1)\n"
                result += segment.text
            }
        }
        return extracted.segments.map(\.text).joined()
    }

    private static func extractBlocking(url: URL, useOCR: Bool) throws -> ExtractedDocument {
        try checkCancellation()
        let ext = url.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else { throw ExtractionError.unsupported(ext.isEmpty ? url.lastPathComponent : ext) }
        switch ext {
        case "pdf": return try extractPDF(url, useOCR: useOCR)
        case "docx", "odt": return try extractZipDocument(url, ext: ext)
        case "pptx": return try PowerPointExtractor.extract(url: url)
        case "ppt": throw ExtractionError.unsupported("Eski .ppt biçimi. PowerPoint veya LibreOffice Impress’te .pptx olarak kaydedin.")
        case "doc": return try extractTextUtility(url)
        default: return try extractPlain(url, ext: ext)
        }
    }

    private static func checkCancellation() throws { try Task.checkCancellation() }

    static func segment(_ text: String, warnings: [String] = []) -> ExtractedDocument {
        let ns = text as NSString
        var result: [DocumentSegment] = []
        var start = 0
        while start < ns.length {
            var end = min(start + maxChunkUTF16, ns.length)
            if end < ns.length {
                let tail = NSRange(location: max(start, end - 800), length: min(800, end - start))
                let separator = ns.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards, range: tail)
                if separator.location != NSNotFound { end = NSMaxRange(separator) }
                end = NSMaxRange(ns.rangeOfComposedCharacterSequence(at: end - 1))
            }
            let part = ns.substring(with: NSRange(location: start, length: end - start))
            if !part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(DocumentSegment(ordinal: result.count, text: part))
            }
            if end >= ns.length { break }
            // Overlap keeps short phrases searchable across preview section boundaries.
            let overlap = max(start + 1, end - 500)
            let boundary = ns.rangeOfCharacter(from: .whitespacesAndNewlines, range: NSRange(location: overlap, length: end - overlap))
            let next = boundary.location == NSNotFound ? end : NSMaxRange(boundary)
            start = max(start + 1, next)
        }
        return ExtractedDocument(segments: result, warnings: warnings, fullText: text)
    }

    private static func extractPlain(_ url: URL, ext: String) throws -> ExtractedDocument {
        try checkCancellation(); let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        let text: String
        if ext == "rtf" {
            #if canImport(AppKit)
            text = NSAttributedString(rtf: data, documentAttributes: nil)?.string ?? ""
            #else
            text = String(data: data, encoding: .utf8) ?? ""
            #endif
        } else if ext == "html" || ext == "htm" {
            text = try decodedText(data, url: url)
        } else { text = try decodedText(data, url: url) }
        let clean = (ext == "html" || ext == "htm") ? stripHTML(text) : text
        let out = segment(clean)
        if out.segments.isEmpty { throw ExtractionError.empty(url.lastPathComponent) }
        return out
    }

    private static func decodedText(_ data: Data, url: URL) throws -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16) { return text }
        if let text = String(data: data, encoding: .utf8) { return text }
        var encoding = String.Encoding.utf8
        if let text = try? String(contentsOf: url, usedEncoding: &encoding) { return text }
        throw ExtractionError.unreadable("Metin kodlaması tanınmadı; UTF-8 veya UTF-16 kullanın.")
    }
    private static func stripHTML(_ value: String) -> String {
        var result = value.replacingOccurrences(of: "(?is)<script[^>]*>.*?</script>|<style[^>]*>.*?</style>|<[^>]+>", with: " ", options: .regularExpression)
        let named = ["amp":"&", "nbsp":" ", "lt":"<", "gt":">", "quot":"\"", "apos":"'", "aring":"å", "Aring":"Å", "oslash":"ø", "Oslash":"Ø", "aelig":"æ", "AElig":"Æ", "ouml":"ö", "Ouml":"Ö", "uuml":"ü", "Uuml":"Ü", "ccedil":"ç", "Ccedil":"Ç"]
        if let regex = try? NSRegularExpression(pattern: "&(#x[0-9A-Fa-f]+|#[0-9]+|[A-Za-z]+);") {
            for match in regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                let code = (result as NSString).substring(with: match.range(at: 1))
                var replacement = named[code]
                if code.hasPrefix("#x"), let number = UInt32(code.dropFirst(2), radix: 16), let scalar = UnicodeScalar(number) { replacement = String(scalar) }
                else if code.hasPrefix("#"), let number = UInt32(code.dropFirst()), let scalar = UnicodeScalar(number) { replacement = String(scalar) }
                if let replacement, let range = Range(match.range, in: result) { result.replaceSubrange(range, with: replacement) }
            }
        }
        return result
    }

    private static func extractTextUtility(_ url: URL) throws -> ExtractedDocument {
        let text = try runProcess("/usr/bin/textutil", ["-convert", "txt", "-stdout", url.path])
        let out = segment(text, warnings: ["DOC, macOS textutil ile dönüştürüldü."])
        if out.segments.isEmpty { throw ExtractionError.empty(url.lastPathComponent) }; return out
    }

    private static func extractZipDocument(_ url: URL, ext: String) throws -> ExtractedDocument {
        let entries = try zipEntries(url)
        let wanted: [String]
        if ext == "odt" { wanted = ["content.xml"] }
        else { wanted = ["word/document.xml", "word/header", "word/footer", "word/footnotes.xml", "word/endnotes.xml", "word/comments.xml"] }
        var text = ""
        for name in entries.names where wanted.contains(where: { name == $0 || name.hasPrefix($0) && name.hasSuffix(".xml") }) {
            try checkCancellation(); let xml = try runProcess("/usr/bin/unzip", ["-p", url.path, name])
            text += "\n" + (try XMLText.extract(xml, odt: ext == "odt"))
        }
        let out = segment(text)
        if out.segments.isEmpty { throw ExtractionError.empty(url.lastPathComponent) }; return out
    }

    private struct ZipInfo { var names: [String] }
    private static func zipEntries(_ url: URL) throws -> ZipInfo {
        let listing = try runProcess("/usr/bin/unzip", ["-l", url.path])
        guard listing.contains("End-of-central-directory") || listing.contains("Length") else { throw ExtractionError.unreadable("bozuk ZIP arşivi") }
        var names: [String] = []
        for line in listing.split(separator: "\n") {
            let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard p.count >= 4, Int(p[0]) != nil, p[1].contains("-") else { continue }
            names.append(p.dropFirst(3).joined(separator: " "))
        }
        return ZipInfo(names: names)
    }

    static func runProcess(_ path: String, _ args: [String], acceptedStatuses: Set<Int32> = [0], timeout: TimeInterval = 30,
                           quality: QualityOfService = .default) throws -> String {
        try checkCancellation()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("belgebul-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let outURL = dir.appendingPathComponent("stdout"), errURL = dir.appendingPathComponent("stderr")
        defer { try? FileManager.default.removeItem(at: dir) }
        FileManager.default.createFile(atPath: outURL.path, contents: nil); FileManager.default.createFile(atPath: errURL.path, contents: nil)
        let out = try FileHandle(forWritingTo: outURL), err = try FileHandle(forWritingTo: errURL)
        let p = Process(); p.standardInput = FileHandle.nullDevice; p.executableURL = URL(fileURLWithPath: path); p.arguments = args; p.standardOutput = out; p.standardError = err
        p.qualityOfService = quality
        defer { try? out.close(); try? err.close() }
        func stop() {
            if p.isRunning { p.terminate() }
            let until = Date().addingTimeInterval(0.5)
            while p.isRunning && Date() < until { Thread.sleep(forTimeInterval: 0.01) }
            if p.isRunning { Darwin.kill(p.processIdentifier, SIGKILL) }
            p.waitUntilExit()
        }
        do { try p.run() } catch { try? out.close(); try? err.close(); throw ExtractionError.conversion(error.localizedDescription) }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning {
            if Task.isCancelled { stop(); throw CancellationError() }
            if Date() > deadline { stop(); throw ExtractionError.conversion("işlem zaman aşımına uğradı") }
            Thread.sleep(forTimeInterval: 0.02)
        }
        p.waitUntilExit(); try? out.close(); try? err.close()
        let data = try Data(contentsOf: outURL, options: [.mappedIfSafe])
        guard acceptedStatuses.contains(p.terminationStatus) else { throw ExtractionError.unreadable("dönüştürücü hata kodu \(p.terminationStatus)") }
        return String(decoding: data, as: UTF8.self)
    }

    private static func extractPDF(_ url: URL, useOCR: Bool) throws -> ExtractedDocument {
        guard let pdf = PDFDocument(url: url) else { throw ExtractionError.unreadable("PDF açılamadı") }
        guard !pdf.isLocked else { throw ExtractionError.unreadable("PDF parola korumalı; önce kilidini açın.") }
        guard pdf.pageCount > 0 else { throw ExtractionError.empty(url.lastPathComponent) }
        var segments: [DocumentSegment] = []
        var emptyPages: [Int] = []
        var warnings: [String] = []
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let available = (try? request.supportedRecognitionLanguages()) ?? []
        if useOCR {
            for (name, codes) in [("Türkçe", ["tr-TR"]), ("İngilizce", ["en-US", "en-GB"]), ("Norveççe", ["nb-NO", "nn-NO", "no-NO"])] where !codes.contains(where: { available.contains($0) }) {
                warnings.append("Bu macOS sürümünde \(name) OCR modeli yok.")
            }
        }
        for i in 0..<pdf.pageCount {
            try checkCancellation()
            guard let page = pdf.page(at: i) else { emptyPages.append(i + 1); continue }
            var text = page.string ?? ""
            var regions: [OCRRegion] = []
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && useOCR {
                do {
                    let result = try ocr(page, available: available)
                    text = result.text; regions = result.regions
                } catch is CancellationError { throw CancellationError() }
                catch { warnings.append("Sayfa \(i + 1) OCR işlemi tamamlanamadı: \(error.localizedDescription)") }
            }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { emptyPages.append(i + 1) }
            else { segments.append(DocumentSegment(ordinal: segments.count, pageIndex: i, text: text, ocrRegions: regions)) }
        }
        if !emptyPages.isEmpty {
            warnings.append("Metin bulunamayan PDF sayfaları: " + emptyPages.prefix(20).map(String.init).joined(separator: ", ") + (emptyPages.count > 20 ? "…" : "") + (useOCR ? ". OCR sonucu alınamadı." : ". Taranmış sayfalar için OCR’yi açın."))
        }
        guard !segments.isEmpty else { throw ExtractionError.empty(warnings.joined(separator: " ")) }
        return ExtractedDocument(segments: segments, warnings: warnings)
    }
    private static func ocr(_ page: PDFPage, available: [String]) throws -> (text: String, regions: [OCRRegion]) {
        let box = page.bounds(for: .mediaBox)
        guard box.width > 0, box.height > 0, box.width.isFinite, box.height.isFinite else { throw ExtractionError.unreadable("PDF sayfa boyutu geçersiz.") }
        let scale = 2200 / max(box.width, box.height)
        let image = page.thumbnail(of: CGSize(width: box.width * scale, height: box.height * scale), for: .mediaBox)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return ("", []) }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let languages = ["tr-TR", "en-US", "nb-NO", "nn-NO"].filter { available.contains($0) }
        if !languages.isEmpty { request.recognitionLanguages = languages }
        try checkCancellation()
        try VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        try checkCancellation()
        var text = ""
        var regions: [OCRRegion] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            if !text.isEmpty { text += "\n" }
            let location = text.utf16.count
            text += candidate.string
            var r = observation.boundingBox
            switch ((page.rotation % 360) + 360) % 360 {
            case 90: r = CGRect(x: 1-r.maxY, y: r.minX, width: r.height, height: r.width)
            case 180: r = CGRect(x: 1-r.maxX, y: 1-r.maxY, width: r.width, height: r.height)
            case 270: r = CGRect(x: r.minY, y: 1-r.maxX, width: r.height, height: r.width)
            default: break
            }
            regions.append(OCRRegion(location: location, length: candidate.string.utf16.count, x: r.minX, y: r.minY, width: r.width, height: r.height))
        }
        return (text, regions)
    }
}

private enum XMLText {
    static let odtText = "urn:oasis:names:tc:opendocument:xmlns:text:1.0"
    static let odtTable = "urn:oasis:names:tc:opendocument:xmlns:table:1.0"
    static func extract(_ xml: String, odt: Bool) throws -> String {
        guard xml.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil else { throw DocumentExtractor.ExtractionError.unreadable("XML DTD desteklenmiyor.") }
        let collector = Collector(odt: odt)
        let parser = XMLParser(data: Data(xml.utf8))
        parser.delegate = collector
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), !collector.failed else { throw DocumentExtractor.ExtractionError.unreadable("Belge XML içeriği bozuk.") }
        return collector.text
    }
    private final class Collector: NSObject, XMLParserDelegate {
        let odt: Bool
        var text = ""
        var failed = false
        private var textDepth = 0
        private var table = TableLayout()
        init(odt: Bool) { self.odt = odt }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if textDepth > 0 { text += string }
            if Task.isCancelled { failed = true; parser.abortParsing() }
        }
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            let isODT = namespaceURI == XMLText.odtText
            let isWord = namespaceURI?.contains("wordprocessingml") == true
            if odt && namespaceURI == XMLText.odtTable {
                switch name {
                case "table": table.startTable(&text)
                case "table-row": table.startRow(text)
                case "table-cell": table.startCell(&text)
                default: break
                }
            } else if odt && isODT {
                if name == "p" || name == "h" { textDepth += 1 }
                if name == "s" { text += String(repeating: " ", count: min(10_000, max(1, Int(attributes["text:c"] ?? attributes["c"] ?? "1") ?? 1))) }
                if name == "tab" { text += "\t" }
                if name == "line-break" { text += "\n" }
            } else if !odt && isWord {
                if name == "t" { textDepth += 1 }
                if name == "tab" { text += "\t" }
                if name == "br" || name == "cr" { text += table.inCell ? " " : "\n" }
                if name == "tbl" { table.startTable(&text) }
                if name == "tr" { table.startRow(text) }
                if name == "tc" { table.startCell(&text) }
            }
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if odt && namespaceURI == XMLText.odtTable {
                switch name {
                case "table": table.endTable(&text)
                case "table-row": table.endRow(&text)
                case "table-cell": table.endCell(&text)
                default: break
                }
            }
            if odt && namespaceURI == XMLText.odtText && (name == "p" || name == "h") { textDepth = max(0, textDepth - 1); text += table.paragraphEnd }
            if !odt && namespaceURI?.contains("wordprocessingml") == true {
                if name == "t" { textDepth = max(0, textDepth - 1) }
                if name == "p" { text += table.paragraphEnd }
                if name == "tc" { table.endCell(&text) }
                if name == "tr" { table.endRow(&text) }
                if name == "tbl" { table.endTable(&text) }
            }
        }
    }
}

/// Lays out each table row on one line with cells separated by " │ ", so previews stay readable.
/// Nested tables stay inside their cell, with their rows separated by "; ".
struct TableLayout {
    private struct Row { var cells = 0; var start = 0; var hasContent = false }
    private var rows: [Row] = []
    /// UTF-8 offsets where the open cells begin; text is never trimmed before them.
    private var cellStarts: [Int] = []
    var inCell: Bool { !cellStarts.isEmpty }
    var paragraphEnd: String { inCell ? " " : "\n" }

    mutating func startTable(_ text: inout String) {
        if inCell { if !text.isEmpty && !text.hasSuffix(" ") { text += " " } }
        else if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        rows.append(Row(start: text.utf8.count))
    }
    mutating func endTable(_ text: inout String) {
        guard rows.popLast() != nil else { return }
        if !rows.isEmpty && text.hasSuffix("; ") { text.removeLast(2) }
    }
    mutating func startRow(_ text: String) {
        guard !rows.isEmpty else { return }
        rows[rows.count - 1] = Row(start: text.utf8.count)
    }
    mutating func endRow(_ text: inout String) {
        guard let row = rows.last else { return }
        if row.hasContent { text += rows.count > 1 ? "; " : "\n" }
        else { while text.utf8.count > row.start { text.removeLast() } }
    }
    mutating func startCell(_ text: inout String) {
        guard !rows.isEmpty else { return }
        if rows[rows.count - 1].cells > 0 { text += " │ " }
        rows[rows.count - 1].cells += 1
        cellStarts.append(text.utf8.count)
    }
    mutating func endCell(_ text: inout String) {
        guard let start = cellStarts.popLast() else { return }
        while text.utf8.count > start, let last = text.last, last.isWhitespace { text.removeLast() }
        if text.utf8.count > start, !rows.isEmpty { rows[rows.count - 1].hasContent = true }
    }
}
