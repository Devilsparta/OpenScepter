import Foundation

/// Pure, deterministic scroll deduplicator & quantizer for the Arc Wheel Switcher.
///
/// Combines:
/// 1. Hardware HID `Report ID 0x02` 1:1 detent steps (zero throttling, exact 1 detent = 1 item).
/// 2. `CGEvent` `.scrollWheel` fallback for trackpad / standard mice with:
///    - 160ms HID echo suppression window so a physical wheel detent is never double-counted;
///    - trackpad momentum coasting rejection (`momentumPhase != 0`);
///    - gesture start (`scrollPhase == 1`), 220ms idle gap, and direction-reversal accumulator resets;
///    - discrete wheel 1:1 mapping without 45ms frame dropping;
///    - 12.0pt remainder-preserving continuous trackpad quantization (clamped to ±3 steps/event).
public struct SwitcherScrollQuantizer: Equatable, Sendable {
    public static let hidDeduplicationWindow: TimeInterval = 0.16
    public static let gestureResetTimeout: TimeInterval = 0.22
    public static let continuousStepThreshold: Double = 12.0
    public static let maxContinuousStepsPerEvent: Int = 3

    public private(set) var lastHIDWheelTimestamp: TimeInterval = 0
    public private(set) var lastCGScrollTimestamp: TimeInterval = 0
    public private(set) var scrollAccumulator: Double = 0

    public init() {}

    public mutating func reset() {
        lastHIDWheelTimestamp = 0
        lastCGScrollTimestamp = 0
        scrollAccumulator = 0
    }

    /// Processes a hardware HID `Report ID 0x02` detent step (`+1` down / `-1` up) with zero throttling.
    public mutating func handleHIDWheelStep(
        _ rawStep: Int,
        now: TimeInterval,
        reverseDirection: Bool = false
    ) -> Int {
        guard rawStep != 0 else { return 0 }
        let unit = rawStep > 0 ? 1 : -1
        lastHIDWheelTimestamp = now
        scrollAccumulator = 0
        return reverseDirection ? -unit : unit
    }

    /// Processes a fallback `CGEvent` `.scrollWheel` event and returns the discrete step delta to apply (`0` if suppressed/accumulating).
    public mutating func handleCGScrollEvent(
        delta: Double,
        isContinuous: Bool,
        scrollPhase: Int64 = 0,
        momentumPhase: Int64 = 0,
        now: TimeInterval,
        reverseDirection: Bool = false
    ) -> Int {
        guard abs(delta) > 0.001 else { return 0 }

        // 1. Suppress macOS CGEvent echoes immediately following a hardware HID 0x02 wheel detent
        if lastHIDWheelTimestamp > 0 && (now - lastHIDWheelTimestamp) < Self.hidDeduplicationWindow {
            return 0
        }

        // 2. Ignore trackpad momentum coasting after fingers lift
        if momentumPhase != 0 {
            return 0
        }

        // 3. Reset accumulator on gesture begin, idle gap > 220ms, or direction reversal
        if scrollPhase == 1
            || (lastCGScrollTimestamp > 0 && (now - lastCGScrollTimestamp) > Self.gestureResetTimeout)
            || (scrollAccumulator > 0 && delta < 0)
            || (scrollAccumulator < 0 && delta > 0) {
            scrollAccumulator = 0
        }
        lastCGScrollTimestamp = now

        // 4. Discrete mouse wheel: 1 non-zero detent event = strictly ±1 step (no 45ms dropping)
        if !isContinuous {
            scrollAccumulator = 0
            let rawStep = delta < 0 ? 1 : -1
            return reverseDirection ? -rawStep : rawStep
        }

        // 5. Continuous trackpad two-finger scroll: 12.0pt remainder-preserving quantizer
        scrollAccumulator += delta
        let magnitude = abs(scrollAccumulator)
        guard magnitude >= Self.continuousStepThreshold else {
            return 0
        }

        let rawCount = Int(magnitude / Self.continuousStepThreshold)
        let consumed = Double(rawCount) * Self.continuousStepThreshold
        let sign: Int
        if scrollAccumulator < 0 {
            scrollAccumulator += consumed
            sign = 1
        } else {
            scrollAccumulator -= consumed
            sign = -1
        }

        let clampedSteps = min(rawCount, Self.maxContinuousStepsPerEvent)
        let effective = sign * clampedSteps
        return reverseDirection ? -effective : effective
    }
}
