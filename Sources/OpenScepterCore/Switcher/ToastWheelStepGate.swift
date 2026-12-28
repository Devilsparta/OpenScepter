import Foundation

/// One physical detent may arrive on both the receiver and the event tap.
public struct ToastWheelStepGate: Equatable, Sendable {
    public static let minimumStepInterval: TimeInterval = 0.18
    public static let hidEchoSuppressionWindow: TimeInterval = 0.16
    private var lastHID: TimeInterval?
    private var lastStep: TimeInterval?
    private var direction = 0

    public init() {}
    public mutating func reset() { self = Self() }

    public mutating func acceptHIDStep(_ step: Int, now: TimeInterval) -> Int {
        guard step != 0 else { return 0 }
        lastHID = now
        return accept(step.signum(), now: now)
    }

    public mutating func acceptCGWheelDelta(_ delta: Int64, now: TimeInterval) -> Int {
        guard delta != 0 else { return 0 }
        if let lastHID, now < lastHID + Self.hidEchoSuppressionWindow { return 0 }
        return accept(delta < 0 ? 1 : -1, now: now)
    }

    private mutating func accept(_ step: Int, now: TimeInterval) -> Int {
        if direction == step, let lastStep, now < lastStep + Self.minimumStepInterval { return 0 }
        lastStep = now
        direction = step
        return step
    }
}
