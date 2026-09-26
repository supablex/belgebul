import XCTest
@testable import BelgeBulCore

final class RefreshScheduleTests: XCTestCase {
    func testBurstWaitsForQuietPeriodButContinuousChangesHaveDeadline() {
        var state = RefreshSchedule()
        state.changed(at: 0)
        XCTAssertEqual(state.nextDeadline, 1)
        state.changed(at: 0.8)
        XCTAssertEqual(state.nextDeadline, 1.8)
        for moment in [1.6, 2.4, 3.2, 4.0, 4.8] { state.changed(at: moment) }
        XCTAssertEqual(state.nextDeadline, 5)
    }
    func testChangeDuringScanCreatesOneFollowUp() {
        var state = RefreshSchedule()
        state.changed(at: 0); state.beginScan()
        XCTAssertNil(state.nextDeadline)
        state.changed(at: 2); state.changed(at: 3)
        XCTAssertNil(state.nextDeadline)
        state.setBusy(false)
        XCTAssertEqual(state.nextDeadline, 4)
        state.beginScan(); state.setBusy(false)
        XCTAssertNil(state.nextDeadline)
    }
    func testCancellationDropsQueuedWorkAndSuppressesActivationUntilNewChange() {
        var state = RefreshSchedule()
        state.beginScan(); state.changed(at: 1); state.cancel(); state.setBusy(false)
        state.catchUp(at: 5)
        XCTAssertNil(state.nextDeadline)
        state.changed(at: 10)
        XCTAssertEqual(state.nextDeadline, 11)
    }
    func testWakeDuringScanQueuesCatchUp() {
        var state = RefreshSchedule()
        state.beginScan(); state.catchUp(at: 10)
        XCTAssertNil(state.nextDeadline)
        state.setBusy(false)
        XCTAssertEqual(state.nextDeadline, 11)
    }
    func testFolderRemovalDefersWithoutDroppingPendingChanges() {
        var state = RefreshSchedule()
        state.changed(at: 2); state.setBusy(true)
        state.changed(at: 3)
        XCTAssertNil(state.nextDeadline)
        state.setBusy(false)
        XCTAssertEqual(state.nextDeadline, 4)
    }
}
