import Foundation

/// Pure scheduling state: callers supply a monotonic clock and own the timer.
public struct RefreshSchedule: Sendable {
    private let quietPeriod: TimeInterval
    private let maximumDelay: TimeInterval
    private var firstChange: TimeInterval?
    private var lastChange: TimeInterval?
    private var busy = false
    private var catchUpSuppressed = false

    public init(quietPeriod: TimeInterval = 1, maximumDelay: TimeInterval = 5) {
        self.quietPeriod = quietPeriod
        self.maximumDelay = maximumDelay
    }
    public var nextDeadline: TimeInterval? {
        guard !busy, let firstChange, let lastChange else { return nil }
        return min(lastChange + quietPeriod, firstChange + maximumDelay)
    }
    public mutating func changed(at now: TimeInterval) {
        catchUpSuppressed = false
        if firstChange == nil { firstChange = now }
        lastChange = now
    }
    public mutating func catchUp(at now: TimeInterval) {
        guard !catchUpSuppressed else { return }
        if firstChange == nil { firstChange = now }
        lastChange = now
    }
    public mutating func beginScan() {
        firstChange = nil; lastChange = nil; busy = true; catchUpSuppressed = false
    }
    public mutating func setBusy(_ value: Bool) { busy = value }
    public mutating func cancel() {
        firstChange = nil; lastChange = nil; catchUpSuppressed = true
    }
}
