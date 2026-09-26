import Foundation
import XCTest
@testable import BelgeBulCore

final class FolderWatcherTests: XCTestCase {
    func testNestedCreationDeliversChange() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BelgeBulWatcher-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let changed = expectation(description: "nested change")
        let watcher = await MainActor.run { FolderWatcher { changed.fulfill() } }
        do { try await MainActor.run { try watcher.start(roots: [root]) } }
        catch FolderWatcherError.couldNotStartStream { throw XCTSkip("FSEvents is unavailable in this sandbox") }
        let nested = root.appendingPathComponent("nested/created.txt")
        try FileManager.default.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("change".utf8).write(to: nested)
        await fulfillment(of: [changed], timeout: 5)
        await MainActor.run { watcher.stop() }
    }

    func testStopSuppressesLaterChange() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BelgeBulWatcher-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let changed = expectation(description: "no change after stop")
        changed.isInverted = true
        let watcher = await MainActor.run { FolderWatcher { changed.fulfill() } }
        do { try await MainActor.run { try watcher.start(roots: [root]); watcher.stop() } }
        catch FolderWatcherError.couldNotStartStream { throw XCTSkip("FSEvents is unavailable in this sandbox") }
        let nested = root.appendingPathComponent("nested/created.txt")
        try FileManager.default.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("change".utf8).write(to: nested)
        await fulfillment(of: [changed], timeout: 1)
    }
}
