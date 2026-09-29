import Foundation
import CryptoKit

/// Renders Office documents to PDF with LibreOffice so previews show the original layout.
/// Results are cached per file version; conversions run one at a time.
public actor OriginalRenderer {
    public static let shared = OriginalRenderer()
    public static let convertibleExtensions: Set<String> = ["docx", "doc", "odt", "rtf", "pptx"]
    private static let soffice: URL? = ["/Applications/LibreOffice.app", NSHomeDirectory() + "/Applications/LibreOffice.app"]
        .map { URL(fileURLWithPath: $0 + "/Contents/MacOS/soffice") }
        .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    /// Conversions use a private clone marked LSUIElement so LibreOffice doesn't bounce in the Dock.
    private static let backgroundSoffice: URL? = soffice.flatMap(backgroundCopy)
    public static var isAvailable: Bool { soffice != nil }
    public static func canRender(_ url: URL) -> Bool { isAvailable && convertibleExtensions.contains(url.pathExtension.lowercased()) }

    public enum Failure: LocalizedError {
        case unavailable, failed
        public var errorDescription: String? {
            switch self {
            case .unavailable: return "Özgün görünüm için LibreOffice gerekli."
            case .failed: return "Belgenin özgün görünümü hazırlanamadı."
            }
        }
    }

    private let cache: URL
    private let maxCacheBytes: Int64 = 2_000_000_000
    private var running: [String: Task<URL, Error>] = [:]
    private var queue: Task<Void, Never>?
    /// Files to render ahead of time: search results first, then the rest of the library.
    private var soon: [URL] = []
    private var later: [URL] = []
    private var worker: Task<Void, Never>?

    public init(cacheDirectory: URL? = nil) {
        cache = cacheDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BelgeBul", isDirectory: true)
    }

    private func location(for url: URL) throws -> (key: String, target: URL) {
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let identity = "1|\(url.standardizedFileURL.path)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values.fileSize ?? 0)"
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return (key, cache.appendingPathComponent("Previews", isDirectory: true).appendingPathComponent(key + ".pdf"))
    }

    /// Renders files in the background so clicking them later is instant. `soon` files (e.g. the
    /// visible search results) jump ahead of the rest; the library-wide warm-up stops when the cache is 70% full.
    public func prefetch(_ urls: [URL], soon isSoon: Bool) {
        let wanted = urls.filter(Self.canRender)
        let wantedSet = Set(wanted)
        if isSoon {
            soon = wanted + soon.filter { !wantedSet.contains($0) }
            later.removeAll(where: wantedSet.contains)
        } else {
            let known = Set(soon + later)
            later += wanted.filter { !known.contains($0) }
        }
        guard worker == nil else { return }
        worker = Task { await self.renderQueued() }
    }

    private func renderQueued() async {
        defer { worker = nil }
        let profile = cache.appendingPathComponent("LibreOfficeProfileBackground", isDirectory: true)
        while let soffice = Self.soffice {
            let url: URL
            if !soon.isEmpty { url = soon.removeFirst() }
            else if !later.isEmpty, cacheBytes() < maxCacheBytes * 7 / 10 { url = later.removeFirst() }
            else { return }
            guard let location = try? location(for: url), running[location.key] == nil,
                  !FileManager.default.fileExists(atPath: location.target.path) else { continue }
            let (key, target) = location
            let task = Task.detached(priority: .background) {
                try Self.convert(url, soffice: soffice, profile: profile, to: target, quality: .background)
                return target
            }
            running[key] = task
            _ = await task.result
            finished(key, task)
        }
    }

    private func cacheBytes() -> Int64 {
        let previews = cache.appendingPathComponent("Previews", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: previews, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// Returns a cached PDF of the document, converting it first when needed.
    public func pdf(for url: URL) async throws -> URL {
        guard let soffice = Self.soffice else { throw Failure.unavailable }
        let (key, target) = try location(for: url)
        while true {
            if FileManager.default.fileExists(atPath: target.path) {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
                return target
            }
            let task: Task<URL, Error>
            if let existing = running[key], !existing.isCancelled { task = existing } else {
                let previous = queue, profile = cache.appendingPathComponent("LibreOfficeProfile", isDirectory: true)
                task = Task.detached(priority: .userInitiated) {
                    await previous?.value
                    // Skip requests the user has already moved away from; a started conversion always finishes and is cached.
                    try Task.checkCancellation()
                    try await Task.detached(priority: .userInitiated) {
                        try Self.convert(url, soffice: soffice, profile: profile, to: target)
                    }.value
                    return target
                }
                running[key] = task
                queue = Task { _ = await task.result }
                Task { _ = await task.result; await self.finished(key, task) }
            }
            do {
                return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            } catch is CancellationError where !Task.isCancelled {
                // Another preview of the same file cancelled the shared request; queue it again.
                continue
            }
        }
    }

    private func finished(_ key: String, _ task: Task<URL, Error>) {
        if running[key] == task { running[key] = nil }
        prune()
    }

    private static func convert(_ url: URL, soffice: URL, profile: URL, to target: URL, quality: QualityOfService = .userInitiated) throws {
        let manager = FileManager.default
        let output = manager.temporaryDirectory.appendingPathComponent("belgebul-render-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: output, withIntermediateDirectories: true)
        try manager.createDirectory(at: profile, withIntermediateDirectories: true)
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: output) }
        _ = try DocumentExtractor.runProcess((backgroundSoffice ?? soffice).path, ["--headless", "--norestore", "--nologo", "--nodefault", "--nolockcheck",
            "-env:UserInstallation=" + profile.absoluteString, "--convert-to", "pdf", "--outdir", output.path, url.path], timeout: 180, quality: quality)
        guard let pdf = try manager.contentsOfDirectory(at: output, includingPropertiesForKeys: nil).first(where: { $0.pathExtension.lowercased() == "pdf" }) else {
            throw Failure.failed
        }
        try? manager.removeItem(at: target)
        try manager.moveItem(at: pdf, to: target)
    }

    private static func backgroundCopy(of soffice: URL) -> URL? {
        let manager = FileManager.default
        let source = soffice.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let info = NSMutableDictionary(contentsOf: source.appendingPathComponent("Contents/Info.plist")),
              let version = info["CFBundleVersion"] as? String else { return nil }
        let directory = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("BelgeBul", isDirectory: true)
        let app = directory.appendingPathComponent("BelgeBul LibreOffice.app", isDirectory: true)
        let stamp = directory.appendingPathComponent("BelgeBul LibreOffice.kaynak")
        let executable = app.appendingPathComponent("Contents/MacOS/soffice")
        let identity = source.path + "|" + version
        if (try? String(contentsOf: stamp, encoding: .utf8)) == identity, manager.isExecutableFile(atPath: executable.path) { return executable }
        let temp = directory.appendingPathComponent("LibreOffice-" + UUID().uuidString + ".app", isDirectory: true)
        defer { try? manager.removeItem(at: temp) }
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            _ = try DocumentExtractor.runProcess("/bin/cp", ["-cR", source.path, temp.path], timeout: 300, quality: .utility)
            info["LSUIElement"] = true
            info["CFBundleIdentifier"] = "com.gurayyilmaz.belgebul.libreoffice"
            // Without these the clone could become a handler for Office files or show up under "Open With".
            for key in ["CFBundleDocumentTypes", "CFBundleURLTypes", "UTExportedTypeDeclarations", "UTImportedTypeDeclarations", "NSServices"] {
                info.removeObject(forKey: key)
            }
            try info.write(to: temp.appendingPathComponent("Contents/Info.plist"))
            _ = try DocumentExtractor.runProcess("/usr/bin/codesign", ["--force", "--sign", "-", temp.path], timeout: 300, quality: .utility)
            try? manager.removeItem(at: app)
            try manager.moveItem(at: temp, to: app)
            try identity.write(to: stamp, atomically: true, encoding: .utf8)
            return executable
        } catch {
            return nil
        }
    }

    private func prune() {
        let previews = cache.appendingPathComponent("Previews", isDirectory: true)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: previews, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { file -> (URL, Date, Int64)? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
            return (file, values.contentModificationDate ?? .distantPast, Int64(values.fileSize ?? 0))
        }
        var total = entries.reduce(0) { $0 + $1.2 }
        guard total > maxCacheBytes else { return }
        entries.sort { $0.1 < $1.1 }
        for (file, _, size) in entries where total > maxCacheBytes * 8 / 10 {
            try? FileManager.default.removeItem(at: file)
            total -= size
        }
    }
}
