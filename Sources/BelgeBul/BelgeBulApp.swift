import SwiftUI
import AppKit
import PDFKit
import BelgeBulCore

enum AppTheme {
    static let accent = Color(red: 0.38, green: 0.44, blue: 0.47)
}

@main
struct BelgeBulApp {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = BelgeBulDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor final class AppModel: ObservableObject {
    @Published var roots: [URL] = []
    @Published var results: [SearchHit] = []
    @Published var fileResults: [SearchHit] = []
    @Published var selected: SearchHit?
    @Published var resultRevision = 0
    @Published var query = ""
    @Published var isScanning = false
    @Published var isRemoving = false
    @Published var isSearching = false
    @Published var progress = IndexProgress()
    @Published var issues: [ScanIssue] = []
    @Published var error: String?
    @Published var useOCR = UserDefaults.standard.bool(forKey: "ocr")
    @Published var focusSearch = false
    @Published var showingIssues = false
    @Published var stats = LibraryStats(documents: 0, segments: 0)
    @Published var isWatching = false
    @Published var watchError: String?
    @Published var shortcutError: String?
    weak var presentingWindow: NSWindow?
    @Published var status = "Aramak için bir klasör ekleyin."
    var busy: Bool { isScanning || isRemoving }
    private var library: DocumentLibrary?
    private var scanTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var generation = 0
    private var scopedRoots = Set<URL>()
    private var watcher: FolderWatcher?
    private var refreshSchedule = RefreshSchedule()
    private var refreshTimer: Task<Void, Never>?
    private var watchGeneration = 0
    private var scanGeneration = 0
    private var activationObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var lastCompletedScan: TimeInterval = 0
    private var indexDirectory: URL?

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("BelgeBul", isDirectory: true)
        indexDirectory = base
        do { library = try DocumentLibrary(databaseURL: base.appendingPathComponent("Library.sqlite")) }
        catch { self.error = error.localizedDescription; status = "Arama dizini açılamadı." }
        let paths = UserDefaults.standard.stringArray(forKey: "rootPaths") ?? []
        let bookmarks = UserDefaults.standard.dictionary(forKey: "rootBookmarks") as? [String: Data] ?? [:]
        roots = paths.map { path in
            var stale = false
            if let data = bookmarks[path], let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale) { return url }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        for root in roots where root.startAccessingSecurityScopedResource() { scopedRoots.insert(root) }
        restartWatching()
        activationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.catchUpAfterActivation() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.catchUpAfterActivation(afterWake: true) }
        }
        Task {
            await updateStats()
            if !roots.isEmpty { scan(automatically: true) }
        }
    }
    deinit {
        refreshTimer?.cancel()
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        for root in scopedRoots { root.stopAccessingSecurityScopedResource() }
    }

    private func restartWatching() {
        watchGeneration += 1
        let epoch = watchGeneration
        watcher?.stop(); watcher = nil
        isWatching = false; watchError = nil
        guard library != nil, !roots.isEmpty else { refreshTimer?.cancel(); return }
        let fresh = FolderWatcher { [weak self] in
            guard let self, self.watchGeneration == epoch else { return }
            self.refreshSchedule.changed(at: ProcessInfo.processInfo.systemUptime)
            self.scheduleAutomaticRefresh()
        }
        do {
            try fresh.start(roots: roots, excluding: indexDirectory.map { [$0] } ?? [])
            watcher = fresh; isWatching = true
        } catch {
            watchError = "Otomatik izleme başlatılamadı. Tara düğmesini kullanın. \(error.localizedDescription)"
        }
    }
    func catchUpAfterActivation(afterWake: Bool = false) {
        guard !roots.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard afterWake || now - lastCompletedScan > 30 else { return }
        if afterWake || !isWatching { restartWatching() }
        refreshSchedule.catchUp(at: now)
        scheduleAutomaticRefresh()
    }
    private func scheduleAutomaticRefresh() {
        refreshTimer?.cancel(); refreshTimer = nil
        guard !roots.isEmpty, let deadline = refreshSchedule.nextDeadline else { return }
        let nanoseconds = UInt64(max(0, deadline - ProcessInfo.processInfo.systemUptime) * 1_000_000_000)
        refreshTimer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: nanoseconds) } catch { return }
            guard let self, !Task.isCancelled, !self.busy else { return }
            self.scan(automatically: true)
        }
    }

    private func persistRoots() {
        UserDefaults.standard.set(roots.map(\.path), forKey: "rootPaths")
        var bookmarks: [String: Data] = [:]
        for root in roots { bookmarks[root.path] = try? root.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) }
        UserDefaults.standard.set(bookmarks, forKey: "rootBookmarks")
    }
    func addFolder() {
        guard !busy, library != nil, presentingWindow?.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Aranacak klasörleri seçin"
        panel.prompt = "Ekle ve tara"
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = true
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let self else { return }
            for url in panel.urls where !self.roots.contains(url) {
                if url.startAccessingSecurityScopedResource() { self.scopedRoots.insert(url) }
                self.roots.append(url)
            }
            self.roots.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            self.persistRoots(); self.restartWatching()
            self.refreshSchedule.changed(at: ProcessInfo.processInfo.systemUptime)
            self.scan(); self.scheduleAutomaticRefresh()
        }
        if let window = presentingWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }
    func remove(_ root: URL) {
        guard !busy, let library else { return }
        isRemoving = true
        refreshSchedule.setBusy(true); refreshTimer?.cancel()
        let previousRoots = roots
        roots.removeAll { $0 == root }
        persistRoots()
        restartWatching()
        searchTask?.cancel(); generation += 1; results = []; fileResults = []; selected = nil; isSearching = false
        let retainedRoots = roots
        Task {
            do {
                try await library.removeDocuments(outside: retainedRoots)
                if scopedRoots.remove(root) != nil { root.stopAccessingSecurityScopedResource() }
                await updateStats()
                status = "Klasör ve arama kayıtları kaldırıldı."
                isRemoving = false
                refreshSchedule.setBusy(false)
                search(); scheduleAutomaticRefresh()
            } catch {
                roots = previousRoots; persistRoots(); restartWatching()
                self.error = error.localizedDescription; isRemoving = false
                refreshSchedule.setBusy(false)
                search(); scheduleAutomaticRefresh()
            }
        }
    }
    func scan(automatically: Bool = false) {
        guard !busy, !roots.isEmpty, let library else { return }
        refreshTimer?.cancel(); refreshTimer = nil; refreshSchedule.beginScan()
        scanGeneration += 1
        let scanEpoch = scanGeneration
        isScanning = true; issues = []; progress = IndexProgress()
        status = automatically ? "Değişiklikler otomatik güncelleniyor…" : "Klasörler taranıyor…"
        UserDefaults.standard.set(useOCR, forKey: "ocr")
        let selectedRoots = roots, ocr = useOCR
        scanTask = Task { [weak self] in
            guard let self else { return }
            do {
                let summary = try await library.refresh(roots: selectedRoots, useOCR: ocr) { [weak self] value in
                    Task { @MainActor in
                        guard let self, self.isScanning, self.scanGeneration == scanEpoch else { return }
                        self.progress = value
                    }
                }
                issues = summary.issues
                status = summary.cancelled ? "Tarama iptal edildi. Yeni değişiklikler izlenmeye devam ediyor." : "\(automatically ? "Otomatik güncellendi" : "Tarama tamamlandı") · \(summary.indexed) belge · \(summary.skipped) atlanan"
                await updateStats()
                lastCompletedScan = ProcessInfo.processInfo.systemUptime
                isScanning = false; scanTask = nil; refreshSchedule.setBusy(false)
                search(); scheduleAutomaticRefresh()
                if OriginalRenderer.isAvailable, let urls = try? await library.documentURLs() {
                    await OriginalRenderer.shared.prefetch(urls, soon: false)
                }
            } catch {
                if automatically { issues = [ScanIssue(path: "Otomatik güncelleme", message: error.localizedDescription)] }
                else { self.error = error.localizedDescription }
                isScanning = false; scanTask = nil; refreshSchedule.setBusy(false); status = "Tarama tamamlanamadı."
                scheduleAutomaticRefresh()
            }
        }
    }
    func cancel() {
        refreshSchedule.cancel(); refreshTimer?.cancel(); refreshTimer = nil
        status = "Tarama durduruluyor…"; scanTask?.cancel()
    }
    private func updateStats() async {
        guard let library else { return }
        do { stats = try await library.stats() } catch { self.error = error.localizedDescription }
    }
    func search() {
        searchTask?.cancel(); generation += 1
        let epoch = generation, value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let library else { results = []; fileResults = []; selected = nil; isSearching = false; return }
        isSearching = true
        searchTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(220))
                try Task.checkCancellation()
                // The library owns a single SQLite connection; keep these searches
                // ordered so filename lookup cannot overlap FTS work.
                let found = try await library.search(query: value)
                try Task.checkCancellation()
                let files = try await library.searchFiles(query: value)
                guard epoch == generation, !Task.isCancelled else { return }
                let previous = selected?.id
                resultRevision += 1
                results = found; fileResults = files
                selected = found.first(where: { $0.id == previous }) ?? files.first(where: { $0.id == previous }) ?? files.first ?? found.first
                isSearching = false
                var seen = Set<URL>()
                let upcoming = (files + found).map(\.url).filter { seen.insert($0).inserted }.prefix(8)
                Task { await OriginalRenderer.shared.prefetch(Array(upcoming), soon: true) }
            } catch is CancellationError { }
            catch { guard epoch == generation else { return }; self.error = error.localizedDescription; isSearching = false; results = []; fileResults = []; selected = nil }
        }
    }
    func open(_ hit: SearchHit) {
        if !NSWorkspace.shared.open(hit.url) { error = "Belge açılamadı. Dosyanın yerinde olduğundan ve uygun uygulamanın kurulu olduğundan emin olun." }
    }
    func reveal(_ hit: SearchHit) { NSWorkspace.shared.activateFileViewerSelecting([hit.url]) }
}

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                Sidebar().frame(minWidth: 210, idealWidth: 220, maxWidth: 300)
                VStack(spacing: 0) {
                    SearchBar()
                    HStack {
                        Text("\(model.fileResults.count) dosya adı · \(model.results.count) içerik")
                        Spacer()
                        if model.isSearching { ProgressView().controlSize(.small) }
                    }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.bottom, 10)
                    Divider()
                    if model.results.isEmpty && model.fileResults.isEmpty { SearchEmptyState() } else { ResultsList() }
                }.frame(minWidth: 230, idealWidth: 270, maxWidth: 340)
                if let hit = model.selected {
                    Preview(hit: hit).id(hit.id + "#\(model.resultRevision)").frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
                } else { Welcome().frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity) }
            }
            Divider()
            HStack(spacing: 8) {
                if model.isScanning { ProgressView().controlSize(.mini) }
                Text(model.isScanning ? "\(model.progress.scanned) dosya · \(model.progress.currentFile)" : model.status).lineLimit(1)
                Spacer()
                Label("Yalnızca bu Mac’te", systemImage: "lock.shield").foregroundStyle(.secondary)
            }.font(.caption).padding(.horizontal, 16).padding(.vertical, 9)
        }
        .alert("BelgeBul", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("Tamam") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .sheet(isPresented: $model.showingIssues) { IssuesView(issues: model.issues) }
    }
}

struct Sidebar: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) {
                Image(systemName: "doc.text.magnifyingglass").font(.system(size: 28)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) { Text("BelgeBul").font(.title2.bold()); Text("BELGELERİNİN İÇİNDE ARA").font(.system(size: 9, weight: .semibold)).tracking(1.2).foregroundStyle(.secondary) }
            }
            HStack { Text("\(model.stats.documents)").font(.system(size: 32, weight: .semibold, design: .rounded)); Text("belge dizinde").font(.callout).foregroundStyle(.secondary) }.padding(.vertical, 5)
            Text("ARAMA KLASÖRLERİ").font(.caption2.bold()).tracking(1.3).foregroundStyle(.secondary)
            if model.isWatching {
                Label("Otomatik güncelleme açık", systemImage: "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(.secondary)
                    .help("Uygulama açıkken klasörler ve alt klasörlerindeki değişiklikler otomatik taranır.")
            } else if let watchError = model.watchError {
                Text(watchError).font(.caption).foregroundStyle(.orange)
            }
            if let shortcutError = model.shortcutError {
                Text(shortcutError).font(.caption).foregroundStyle(.orange)
            } else {
                Label("Göster ve ara · ⌥S", systemImage: "keyboard").font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if model.roots.isEmpty { Text("Belgelerinin bulunduğu klasörleri ekle. Alt klasörler de aranır.").font(.callout).foregroundStyle(.secondary) }
                    ForEach(model.roots, id: \.self) { root in
                        HStack(alignment: .top, spacing: 9) {
                            Image(systemName: "folder.fill").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) { Text(root.lastPathComponent).font(.callout.weight(.medium)); Text(root.deletingLastPathComponent().path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                            Spacer(minLength: 0)
                            Button { model.remove(root) } label: { Image(systemName: "minus.circle").foregroundStyle(.secondary) }.buttonStyle(.plain).disabled(model.busy).help("Klasörü ve arama kayıtlarını kaldır")
                        }.help(root.path)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Button { model.addFolder() } label: { Label("Klasör ekle", systemImage: "plus").frame(maxWidth: .infinity) }.buttonStyle(.bordered).disabled(model.busy)
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Toggle("Taranmış PDF’lerde OCR", isOn: $model.useOCR).toggleStyle(.switch).controlSize(.small).disabled(model.busy)
                Text("Türkçe · Norsk · English").font(.caption).foregroundStyle(.secondary)
                Text("PDF · Word · Writer · PowerPoint\nTXT · Markdown · RTF · HTML").font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !model.issues.isEmpty { Button("\(model.issues.count) uyarıyı görüntüle") { model.showingIssues = true }.buttonStyle(.bordered).tint(.orange) }
            Button { model.isScanning ? model.cancel() : model.scan() } label: {
                Label(model.isScanning ? "Taramayı durdur" : "Tara / Güncelle", systemImage: model.isScanning ? "stop.circle" : "arrow.triangle.2.circlepath").frame(maxWidth: .infinity)
            }.buttonStyle(.bordered).tint(AppTheme.accent).disabled(model.roots.isEmpty || model.isRemoving)
        }.padding(22).foregroundStyle(.primary).background(Color.white)
    }
}

struct SearchBar: View {
    @EnvironmentObject private var model: AppModel
    @FocusState private var focused: Bool
    var body: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(AppTheme.accent)
            TextField("Dosya adı veya içerik ara…", text: $model.query).textFieldStyle(.plain).focused($focused)
                .help("Birden fazla sözcük belgenin herhangi bir yerinde aranır; en ilgili belgeler önce gelir. Tüm sözcükleri içeren, sözcükleri yan yana veya yakın geçen belgeler öne çıkar. Tam ifade için çift tırnak kullan: \"pankreatit behandling\".")
                .onChange(of: model.query) { _ in model.search() }.onSubmit { model.search() }
            if !model.query.isEmpty { Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain) }
        }.padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10)).padding(14)
            .onAppear { if model.focusSearch { focused = true; model.focusSearch = false } }
            .onChange(of: model.focusSearch) { value in if value { focused = true; model.focusSearch = false } }
    }
}
struct SearchEmptyState: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: model.query.isEmpty ? "text.magnifyingglass" : "magnifyingglass").font(.largeTitle).foregroundStyle(.secondary)
            Text(model.query.isEmpty ? "Bir sözcük veya ifade yaz" : (model.isSearching ? "Aranıyor…" : "Eşleşme bulunamadı")).font(.headline)
            Text(model.query.isEmpty ? "Sözcükler belgenin herhangi bir yerinde aranır; en ilgili sonuçlar önce gelir. Tam ifade için çift tırnak kullan." : "İfadenin yazımını kontrol et veya tek bir sözcükle ara.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if model.isScanning { Text("Tarama sürüyor; sonuçlar tamamlandığında güncellenir.").font(.caption).foregroundStyle(AppTheme.accent) }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
struct ResultsList: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                if !model.fileResults.isEmpty {
                    SectionLabel(title: "Dosya adları", count: model.fileResults.count)
                    ForEach(model.fileResults) { hit in FileResultRow(hit: hit) }
                }
                if !model.results.isEmpty {
                    SectionLabel(title: "İçerik eşleşmeleri", count: model.results.count)
                    ForEach(model.results) { hit in ContentResultRow(hit: hit) }
                }
            }.padding(8)
        }
    }
}
struct SectionLabel: View {
    let title: String
    let count: Int
    var body: some View {
        HStack { Text(title).font(.caption.bold()); Text(count == 200 ? "İlk 200" : "\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary); Spacer() }
            .foregroundStyle(AppTheme.accent).padding(.horizontal, 7).padding(.top, 8)
    }
}
struct FileResultRow: View {
    @EnvironmentObject private var model: AppModel
    let hit: SearchHit
    var body: some View {
        Button { model.selected = hit } label: {
            HStack(spacing: 10) {
                Image(systemName: "doc").foregroundStyle(AppTheme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(hit.fileName).font(.callout.bold()).lineLimit(1)
                    Text(hit.url.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Text(hit.url.pathExtension.uppercased()).font(.caption2).foregroundStyle(.secondary)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(model.selected?.id == hit.id ? AppTheme.accent.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain).help(hit.url.path)
    }
}
struct ContentResultRow: View {
    @EnvironmentObject private var model: AppModel
    let hit: SearchHit
    var body: some View {
        Button { model.selected = hit } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack { Image(systemName: hit.segment.pageIndex == nil ? "doc.text" : "doc.richtext").foregroundStyle(AppTheme.accent); Text(hit.fileName).font(.callout.bold()).lineLimit(1); Spacer(minLength: 0) }
                Text(hit.snippet).font(.callout).foregroundStyle(.secondary).lineLimit(3).multilineTextAlignment(.leading)
                if !hit.missingTerms.isEmpty {
                    Text("Eksik: " + hit.missingTerms.joined(separator: ", ")).font(.caption).strikethrough().foregroundStyle(.secondary)
                }
                HStack { Text(hit.url.pathExtension.uppercased()); Text("·"); Text(hit.segment.pageIndex.map { "Sayfa \($0 + 1)" } ?? hit.segment.slideIndex.map { "Slayt \($0 + 1)" } ?? "Metin bölümü \(hit.segment.ordinal + 1)"); Spacer() }.font(.caption2).foregroundStyle(.secondary)
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(model.selected?.id == hit.id ? AppTheme.accent.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain).help(hit.url.path)
    }
}
struct Welcome: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "doc.text.magnifyingglass").font(.system(size: 64, weight: .light)).foregroundStyle(AppTheme.accent)
            Text("Aradığın cümle,\nartık kaybolmasın.").font(.system(size: 32, weight: .semibold, design: .rounded)).multilineTextAlignment(.center)
            Text("Word, Writer ve PDF belgelerinin içinde ara.\nBir sonuca tıkla, doğrudan bulunan metne git.").foregroundStyle(.secondary).multilineTextAlignment(.center)
            if model.roots.isEmpty { Button("İlk klasörünü ekle") { model.addFolder() }.buttonStyle(.bordered).controlSize(.large) }
            Text("Belgelerin Mac’inde kalır.").font(.caption).foregroundStyle(.secondary)
        }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
struct Preview: View {
    let hit: SearchHit
    var body: some View {
        if hit.kind == .fileName {
            FilePreview(hit: hit)
        } else {
            ContentPreview(hit: hit)
        }
    }
}
struct ContentPreview: View {
    @EnvironmentObject private var model: AppModel
    let hit: SearchHit
    @State private var match = 0
    @State private var previewError: String?
    @State private var renderedCount: Int?
    private var matchCount: Int { renderedCount ?? hit.matchRanges.count }
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(hit.fileName).font(.title3.bold()).lineLimit(1)
                Text(hit.url.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                HStack {
                    Button { model.open(hit) } label: { Label("Özgün dosyayı aç", systemImage: "arrow.up.forward.app") }
                    Button { model.reveal(hit) } label: { Image(systemName: "folder") }.help("Finder’da göster")
                    Spacer()
                    Text("\(matchCount == 0 ? 0 : match + 1) / \(matchCount)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Button { match = max(0, match - 1) } label: { Image(systemName: "chevron.up") }.disabled(match == 0).help("Önceki eşleşme")
                    Button { match = min(matchCount - 1, match + 1) } label: { Image(systemName: "chevron.down") }.disabled(match >= matchCount - 1).help("Sonraki eşleşme")
                }.controlSize(.small)
                Text(hit.segment.pageIndex.map { "PDF · Sayfa \($0 + 1)" + (hit.segment.ocrRegions.isEmpty ? "" : " · OCR") }
                     ?? (OriginalRenderer.canRender(hit.url) ? "Özgün görünüm" + (hit.segment.slideIndex.map { " · Slayt \($0 + 1)" } ?? "") : nil)
                     ?? hit.segment.slideIndex.map { "Slayt \($0 + 1) · Metin önizlemesi" } ?? "Metin önizlemesi · Özgün sayfa düzeni korunmaz")
                    .font(.caption).foregroundStyle(AppTheme.accent)
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            if let previewError {
                VStack(spacing: 12) { Image(systemName: "exclamationmark.triangle").font(.largeTitle); Text(previewError).multilineTextAlignment(.center); Button("Dizini güncelle") { model.scan() } }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if hit.segment.pageIndex != nil {
                PDFPreview(hit: hit, activeMatch: match, error: $previewError)
            } else if OriginalRenderer.canRender(hit.url) {
                OriginalPreview(url: hit.url, hit: hit, activeMatch: $match, matchCount: $renderedCount) {
                    HighlightedText(text: hit.segment.text, ranges: hit.matchRanges, activeMatch: match)
                }
            } else {
                HighlightedText(text: hit.segment.text, ranges: hit.matchRanges, activeMatch: match)
            }
        }.onChange(of: hit.matchRanges) { _ in match = 0 }
        .onChange(of: hit.segment.text) { _ in match = 0; previewError = nil }
    }
}

struct FilePreview: View {
    @EnvironmentObject private var model: AppModel
    let hit: SearchHit
    @State private var error: String?
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(hit.fileName).font(.title3.bold()).lineLimit(1)
                Text(hit.url.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                HStack {
                    Button { model.open(hit) } label: { Label("Özgün dosyayı aç", systemImage: "arrow.up.forward.app") }
                    Button { model.reveal(hit) } label: { Image(systemName: "folder") }.help("Finder’da göster")
                    Spacer()
                    Text(hit.url.pathExtension.uppercased()).font(.caption).foregroundStyle(.secondary)
                }.controlSize(.small)
                Text(hit.url.pathExtension.lowercased() == "pdf" ? "PDF · Belgenin tamamı" : OriginalRenderer.canRender(hit.url) ? "Özgün görünüm · Belgenin tamamı" : "Tam metin önizlemesi · Özgün sayfa düzeni korunmaz")
                    .font(.caption).foregroundStyle(AppTheme.accent)
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            if let error {
                VStack(spacing: 12) { Image(systemName: "exclamationmark.triangle").font(.largeTitle); Text(error).multilineTextAlignment(.center); Button("Dizini güncelle") { model.scan() } }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if hit.url.pathExtension.lowercased() == "pdf" {
                FilePDFPreview(url: hit.url, error: $error)
            } else if OriginalRenderer.canRender(hit.url) {
                OriginalPreview(url: hit.url, hit: nil, activeMatch: .constant(0), matchCount: .constant(nil)) { FileTextPreview(url: hit.url, error: $error) }
            } else {
                FileTextPreview(url: hit.url, error: $error)
            }
        }
    }
}

/// Full extracted text; loaded only when shown, so it never competes with the original-layout preview.
struct FileTextPreview: View {
    let url: URL
    @Binding var error: String?
    @State private var text: String?
    @State private var isLoading = true
    var body: some View {
        Group {
            if isLoading {
                ProgressView("Belge metni yükleniyor…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let text {
                HighlightedText(text: text, ranges: [], activeMatch: 0)
            } else {
                Text("Önizleme metni bulunamadı.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: url) {
            isLoading = true; text = nil
            do {
                let value = try await DocumentExtractor.previewText(url: url)
                guard !Task.isCancelled else { return }
                text = value; isLoading = false
            } catch is CancellationError { }
            catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription; isLoading = false
            }
        }
    }
}

struct FilePDFPreview: NSViewRepresentable {
    let url: URL
    @Binding var error: String?
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView(); view.autoScales = true; view.displayMode = .singlePageContinuous; view.displayDirection = .vertical; view.backgroundColor = .controlBackgroundColor
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        guard view.document == nil else { return }
        guard let document = PDFDocument(url: url), !document.isLocked else {
            DispatchQueue.main.async { error = "PDF açılamadı. Dosya taşınmış, silinmiş veya parola korumalı olabilir." }; return
        }
        view.document = document
        if let page = document.page(at: 0) { view.go(to: page) }
    }
}

struct PDFPreview: NSViewRepresentable {
    let hit: SearchHit
    let activeMatch: Int
    @Binding var error: String?
    final class Coordinator { var key = ""; var document: PDFDocument?; var overlays: [PDFAnnotation] = [] }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView(); view.autoScales = true; view.displayMode = .singlePageContinuous; view.displayDirection = .vertical; view.backgroundColor = .controlBackgroundColor
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        let coordinator = context.coordinator
        let key = hit.id + "#\(activeMatch)#" + hit.matchRanges.map { "\($0.location):\($0.length)" }.joined(separator: ",")
        guard key != coordinator.key else { return }
        coordinator.key = key
        // Stepping through matches reuses the open document instead of reloading the whole PDF.
        let document: PDFDocument
        if let open = coordinator.document {
            document = open
        } else {
            guard let opened = PDFDocument(url: hit.url), !opened.isLocked, let page = opened.page(at: hit.segment.pageIndex ?? 0) else {
                DispatchQueue.main.async { error = "PDF açılamadı. Dosya taşınmış, silinmiş veya parola korumalı olabilir." }; return
            }
            if hit.segment.ocrRegions.isEmpty && page.string != hit.segment.text {
                DispatchQueue.main.async { error = "Belge son taramadan sonra değişti. Doğru konum için dizini güncelleyin." }; return
            }
            document = opened; coordinator.document = opened
            view.document = opened
            view.go(to: page)
        }
        guard let page = document.page(at: hit.segment.pageIndex ?? 0) else { return }
        for annotation in coordinator.overlays { annotation.page?.removeAnnotation(annotation) }
        coordinator.overlays = []
        let ranges = hit.matchRanges
        let selectedRange = ranges.indices.contains(activeMatch) ? ranges[activeMatch] : ranges.first
        if hit.segment.ocrRegions.isEmpty {
            let selections = ranges.compactMap { page.selection(for: $0) }
            for (index, selection) in selections.enumerated() {
                selection.color = index == activeMatch ? NSColor.systemOrange.withAlphaComponent(0.6) : NSColor.systemYellow.withAlphaComponent(0.55)
            }
            view.highlightedSelections = selections
            if selections.indices.contains(activeMatch) { view.go(to: selections[activeMatch]) }
        } else {
            let box = page.bounds(for: .mediaBox)
            for region in hit.segment.ocrRegions where ranges.contains(where: { NSIntersectionRange($0, NSRange(location: region.location, length: region.length)).length > 0 }) {
                let rect = CGRect(x: box.minX + region.x * box.width, y: box.minY + region.y * box.height, width: region.width * box.width, height: region.height * box.height)
                let annotation = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
                annotation.color = .clear; annotation.interiorColor = NSColor.systemYellow.withAlphaComponent(0.35)
                page.addAnnotation(annotation)
                coordinator.overlays.append(annotation)
                if let selectedRange, NSIntersectionRange(selectedRange, NSRange(location: region.location, length: region.length)).length > 0 { view.go(to: rect.insetBy(dx: -12, dy: -24), on: page) }
            }
        }
    }
}
final class TextPreviewScrollView: NSScrollView {
    override func layout() {
        super.layout()
        guard let text = documentView as? NSTextView, let container = text.textContainer else { return }
        let width = max(100, contentSize.width)
        container.containerSize = NSSize(width: max(50, width - 2 * text.textContainerInset.width), height: CGFloat.greatestFiniteMagnitude)
        text.layoutManager?.ensureLayout(for: container)
        let height = max(contentSize.height, (text.layoutManager?.usedRect(for: container).height ?? 0) + 2 * text.textContainerInset.height)
        let size = NSSize(width: width, height: height)
        if text.frame.size != size { text.setFrameSize(size) }
    }
}

struct HighlightedText: NSViewRepresentable {
    let text: String
    let ranges: [NSRange]
    let activeMatch: Int
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = TextPreviewScrollView(); scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.drawsBackground = true
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        view.isEditable = false; view.isSelectable = true; view.isRichText = true
        view.minSize = NSSize(width: 0, height: 0); view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true; view.isHorizontallyResizable = false; view.autoresizingMask = [.width]
        view.textContainerInset = NSSize(width: 24, height: 24)
        view.textContainer?.containerSize = NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = false
        scroll.documentView = view
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = 6; paragraph.paragraphSpacing = 9
        let attributed = NSMutableAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph])
        for (index, range) in ranges.enumerated() where range.location != NSNotFound && NSMaxRange(range) <= attributed.length {
            attributed.addAttribute(.backgroundColor, value: index == activeMatch ? NSColor.systemOrange.withAlphaComponent(0.5) : NSColor.systemYellow.withAlphaComponent(0.35), range: range)
        }
        view.textStorage?.setAttributedString(attributed)
        scroll.needsLayout = true
        scroll.layoutSubtreeIfNeeded()
        if ranges.indices.contains(activeMatch) {
            let range = ranges[activeMatch]
            DispatchQueue.main.async { view.scrollRangeToVisible(range) }
        }
    }
}
struct IssuesView: View {
    @Environment(\.dismiss) private var dismiss
    let issues: [ScanIssue]
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack { Text("Tarama uyarıları").font(.title2.bold()); Spacer(); Button("Kapat") { dismiss() }.keyboardShortcut(.cancelAction) }
            Text("Okunamayan belgeler ve arama kapsamını etkileyen durumlar. En fazla 100 kayıt gösterilir.").foregroundStyle(.secondary)
            List(issues) { issue in VStack(alignment: .leading, spacing: 5) { Text(URL(fileURLWithPath: issue.path).lastPathComponent).font(.headline); Text(issue.message); Text(issue.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }.padding(.vertical, 5) }
        }.padding(24).frame(width: 680, height: 440)
    }
}
