import CoreServices
import Foundation

public enum FolderWatcherError: LocalizedError {
    case noRoots
    case invalidRoot(URL)
    case couldNotCreateStream
    case couldNotStartStream

    public var errorDescription: String? {
        switch self {
        case .noRoots: return "Klasör izleyici için en az bir kök klasör gerekir."
        case .invalidRoot(let url): return "İzlenecek klasör bulunamadı veya okunamıyor: \(url.path)"
        case .couldNotCreateStream: return "Klasör değişiklikleri için FSEvents akışı oluşturulamadı."
        case .couldNotStartStream: return "Klasör değişiklikleri için FSEvents akışı başlatılamadı."
        }
    }
}

@MainActor
public final class FolderWatcher {
    private final class ContextBox {
        private let lock = NSLock()
        private var active = true
        private let callback: @MainActor () -> Void
        private let excludedPaths: [String]

        init(callback: @escaping @MainActor () -> Void, excludedPaths: [String] = []) {
            self.callback = callback; self.excludedPaths = excludedPaths
        }

        func accepts(path: String, flags: FSEventStreamEventFlags) -> Bool {
            guard !excludedPaths.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { return false }
            let isDirectory = flags & UInt32(kFSEventStreamEventFlagItemIsDir) != 0
            let rescanFlags = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged)
            let directoryChanges = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed)
            return flags & rescanFlags != 0 || (isDirectory && flags & directoryChanges != 0) || (!isDirectory && DocumentExtractor.supportedExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased()))
        }

        func deactivate() {
            lock.lock(); active = false; lock.unlock()
        }

        private func isActive() -> Bool {
            lock.lock(); defer { lock.unlock() }; return active
        }

        func deliver() {
            lock.lock(); let shouldDeliver = active; lock.unlock()
            guard shouldDeliver else { return }
            Task { @MainActor [self] in
                if isActive() { callback() }
            }
        }
    }

    private var stream: FSEventStreamRef?
    private var context: ContextBox?
    private let callback: @MainActor () -> Void

    public init(onChange: @escaping @MainActor () -> Void) {
        self.callback = onChange
    }

    isolated deinit { stop() }

    public func start(roots: [URL], excluding: [URL] = []) throws {
        stop()

        let candidates = roots
            .filter(\.isFileURL)
            .map { $0.standardizedFileURL.resolvingSymlinksInPath() }
        guard !candidates.isEmpty else { throw FolderWatcherError.noRoots }

        var directories: [URL] = []
        let manager = FileManager.default
        for root in candidates.sorted(by: { $0.path.count < $1.path.count }) {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: root.path, isDirectory: &isDirectory),
                  isDirectory.boolValue,
                  manager.isReadableFile(atPath: root.path) else {
                throw FolderWatcherError.invalidRoot(root)
            }
            let isCovered = directories.contains { root.path == $0.path || root.path.hasPrefix($0.path == "/" ? "/" : $0.path + "/") }
            if !isCovered { directories.append(root) }
        }

        let excludedPaths = excluding.filter(\.isFileURL).map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
        let context = ContextBox(callback: callback, excludedPaths: excludedPaths)
        self.context = context
        let paths = directories.map(\.path) as NSArray
        var streamContext = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(context).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                _ = Unmanaged<ContextBox>.fromOpaque(pointer).retain()
                return pointer
            },
            release: { pointer in
                if let pointer { Unmanaged<ContextBox>.fromOpaque(pointer).release() }
            },
            copyDescription: nil
        )
        let streamCallback: FSEventStreamCallback = { _, info, count, pathsPointer, flagsPointer, _ in
            guard let info else { return }
            let context = Unmanaged<ContextBox>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(pathsPointer, to: NSArray.self)
            for index in 0..<count {
                let path = paths[index] as? String ?? ""
                let eventFlags = flagsPointer[index]
                if context.accepts(path: path, flags: eventFlags) {
                    context.deliver()
                    return
                }
            }
        }
        guard let newStream = FSEventStreamCreate(
            nil, streamCallback, &streamContext, paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagUseCFTypes)
        ) else { throw FolderWatcherError.couldNotCreateStream }

        FSEventStreamSetDispatchQueue(newStream, .main)
        guard FSEventStreamStart(newStream) else {
            FSEventStreamInvalidate(newStream)
            FSEventStreamRelease(newStream)
            throw FolderWatcherError.couldNotStartStream
        }
        stream = newStream
        self.context = context
    }

    public func stop() {
        context?.deactivate()
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        self.context = nil
    }
}
