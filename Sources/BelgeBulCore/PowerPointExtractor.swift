import Foundation

/// Reads slide order from the presentation relationships, never from ZIP filenames.
enum PowerPointExtractor {
    enum Failure: LocalizedError {
        case invalid(String)
        var errorDescription: String? { switch self { case .invalid(let message): return "PowerPoint okunamadı: \(message)" } }
    }
    static func extract(url: URL) throws -> ExtractedDocument {
        try Task.checkCancellation()
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("belgebul-pptx-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        // A single unzip of the text parts only; spawning one process per slide made previews slow.
        // Exit status 11 means an optional pattern (e.g. notes) had no match.
        _ = try DocumentExtractor.runProcess("/usr/bin/unzip", ["-qq", "-o", url.path,
            "ppt/presentation.xml", "ppt/_rels/presentation.xml.rels", "ppt/slides/*.xml", "ppt/slides/_rels/*.rels", "ppt/notesSlides/*.xml",
            "-d", directory.path], acceptedStatuses: [0, 11])
        let root = directory.resolvingSymlinksInPath().path + "/"
        func read(_ path: String) throws -> String? {
            guard !path.contains(".."), !path.hasPrefix("/"), !path.contains("\\") else { throw Failure.invalid("Geçersiz arşiv yolu.") }
            let file = directory.appendingPathComponent(path)
            guard manager.fileExists(atPath: file.path) else { return nil }
            let attributes = try manager.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular, file.resolvingSymlinksInPath().path.hasPrefix(root) else {
                throw Failure.invalid("Arşivde beklenmeyen dosya bağlantısı.")
            }
            return String(decoding: try Data(contentsOf: file), as: UTF8.self)
        }
        func resolve(_ target: String, from base: String, inside folder: String) -> String? {
            guard let resolved = URL(string: target, relativeTo: URL(string: "https://archive.invalid/" + base)!)?.absoluteURL,
                  resolved.host == "archive.invalid", resolved.scheme == "https", resolved.query == nil, resolved.fragment == nil,
                  resolved.path.hasPrefix("/" + folder), resolved.path.hasSuffix(".xml") else { return nil }
            return String(resolved.path.dropFirst())
        }
        guard let presentation = try read("ppt/presentation.xml"), let relationships = try read("ppt/_rels/presentation.xml.rels") else {
            throw Failure.invalid("Sunum dosyası eksik.")
        }
        let order = OrderCollector()
        try parse(presentation, delegate: order)
        let relationshipsCollector = RelationshipCollector(typeSuffix: "/slide")
        try parse(relationships, delegate: relationshipsCollector)
        guard !order.ids.isEmpty else { throw Failure.invalid("Sunumda slayt listesi yok.") }
        var segments: [DocumentSegment] = []
        var emptySlides: [Int] = []
        var fullText = ""
        for (index, id) in order.ids.enumerated() {
            try Task.checkCancellation()
            guard let target = relationshipsCollector.targets[id], let path = resolve(target, from: "ppt/", inside: "ppt/slides/") else {
                throw Failure.invalid("Geçersiz veya dış kaynağa bağlı slayt ilişkisi.")
            }
            guard let slideXML = try read(path) else { throw Failure.invalid("Slayt bulunamadı: \(path)") }
            let collector = TextCollector()
            try parse(slideXML, delegate: collector)
            var text = collector.text
            let name = (path as NSString).lastPathComponent
            if let rels = try read("ppt/slides/_rels/\(name).rels") {
                let notesRelationship = RelationshipCollector(typeSuffix: "/notesSlide")
                try parse(rels, delegate: notesRelationship)
                if let target = notesRelationship.targets.values.first, let notesPath = resolve(target, from: "ppt/slides/", inside: "ppt/notesSlides/"),
                   let notesXML = try read(notesPath) {
                    let notes = TextCollector(excludedPlaceholders: ["sldImg", "sldNum", "hdr", "ftr", "dt"])
                    try parse(notesXML, delegate: notes)
                    if !notes.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
                        text += (text.isEmpty ? "" : "\n") + "Notlar:\n" + notes.text
                    }
                }
            }
            if !fullText.isEmpty { fullText += "\n" }
            fullText += "Slayt \(index + 1)\n"
            fullText += text
            let extracted = DocumentExtractor.segment(text)
            if extracted.segments.isEmpty { emptySlides.append(index + 1) }
            for segment in extracted.segments {
                segments.append(DocumentSegment(ordinal: segments.count, text: segment.text, slideIndex: index))
            }
        }
        guard !segments.isEmpty else { throw Failure.invalid("Slaytlarda çıkarılabilir metin yok; yalnızca resim içeren slaytlar aranamaz.") }
        let warnings = emptySlides.isEmpty ? [] : ["Metin bulunamayan slaytlar: " + emptySlides.prefix(20).map(String.init).joined(separator: ", ") + ". Slayt resimlerine OCR uygulanmaz."]
        return ExtractedDocument(segments: segments, warnings: warnings, fullText: fullText)
    }
    private static func parse(_ xml: String, delegate: XMLParserDelegate) throws {
        guard xml.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil else { throw Failure.invalid("DTD içeren XML desteklenmiyor.") }
        let parser = XMLParser(data: Data(xml.utf8))
        parser.shouldResolveExternalEntities = false; parser.shouldProcessNamespaces = false; parser.delegate = delegate
        guard parser.parse() else { throw Failure.invalid("Bozuk XML.") }
        try Task.checkCancellation()
    }
    private final class OrderCollector: NSObject, XMLParserDelegate {
        var ids: [String] = []
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            if name.split(separator: ":").last == "sldId", let id = attributes.first(where: { $0.key.hasSuffix(":id") })?.value { ids.append(id) }
        }
    }
    private final class RelationshipCollector: NSObject, XMLParserDelegate {
        let typeSuffix: String
        var targets: [String: String] = [:]
        init(typeSuffix: String) { self.typeSuffix = typeSuffix }
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            if name.split(separator: ":").last == "Relationship", attributes["TargetMode"] != "External", attributes["Type"]?.hasSuffix(typeSuffix) == true,
               let id = attributes["Id"], let target = attributes["Target"] { targets[id] = target }
        }
    }
    private final class TextCollector: NSObject, XMLParserDelegate {
        let excludedPlaceholders: Set<String>
        var text = ""
        var inText = false
        private var table = TableLayout()
        /// Open shapes: placeholder type and the UTF-8 offset where the shape's text begins.
        private var shapes: [(placeholder: String?, start: Int)] = []
        init(excludedPlaceholders: Set<String> = []) { self.excludedPlaceholders = excludedPlaceholders }
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch name.split(separator: ":").last {
            case "t": inText = true
            case "br": text += table.inCell ? " " : "\n"
            case "tbl": table.startTable(&text)
            case "tr": table.startRow(text)
            case "tc": table.startCell(&text)
            case "sp": shapes.append((nil, text.utf8.count))
            case "ph": if !shapes.isEmpty { shapes[shapes.count - 1].placeholder = attributes["type"] ?? "body" }
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters value: String) { if inText { text += value }; if Task.isCancelled { parser.abortParsing() } }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch name.split(separator: ":").last {
            case "t": inText = false
            case "p": text += table.paragraphEnd
            case "tc": table.endCell(&text)
            case "tr": table.endRow(&text)
            case "tbl": table.endTable(&text)
            case "sp":
                if let shape = shapes.popLast(), let placeholder = shape.placeholder, excludedPlaceholders.contains(placeholder) {
                    text = String(decoding: text.utf8.prefix(shape.start), as: UTF8.self)
                }
            default: break
            }
        }
    }
}
