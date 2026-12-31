import Foundation

public enum QuickSkillOption: Equatable, Sendable {
    case rawDictation
    case skill(VoiceSkill)

    public var id: String {
        switch self {
        case .rawDictation:
            return "__raw_dictation__"
        case .skill(let skill):
            return skill.id
        }
    }

    public var displayName: String {
        switch self {
        case .rawDictation:
            return "原话直出"
        case .skill(let skill):
            return skill.name
        }
    }

    public var iconName: String {
        switch self {
        case .rawDictation:
            return "waveform"
        case .skill(let skill):
            return skill.iconName
        }
    }

    public var skill: VoiceSkill? {
        switch self {
        case .rawDictation:
            return nil
        case .skill(let skill):
            return skill
        }
    }

    public var compactBadgeLabel: String {
        switch self {
        case .rawDictation:
            return "原话直出"
        case .skill(let skill):
            return skill.isGlobalSkill ? "🌐 \(skill.name)" : "⚡ \(skill.name)"
        }
    }
}

public struct HUDQuickSkillPill: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let iconName: String
    public let isRawDictation: Bool
    public let isGlobalSkill: Bool
    public let isPreviewHighlighted: Bool
    public let isCurrentlyConfirmed: Bool

    public init(
        id: String,
        title: String,
        iconName: String,
        isRawDictation: Bool,
        isGlobalSkill: Bool = false,
        isPreviewHighlighted: Bool,
        isCurrentlyConfirmed: Bool
    ) {
        self.id = id
        self.title = title
        self.iconName = iconName
        self.isRawDictation = isRawDictation
        self.isGlobalSkill = isGlobalSkill
        self.isPreviewHighlighted = isPreviewHighlighted
        self.isCurrentlyConfirmed = isCurrentlyConfirmed
    }
}

/// Deterministic state machine for live chorded skill switching while holding Button A during dictation:
/// - Tapping Button C -> `cycleNext()` immediately selects & highlights the next option in the floating preview strip;
///   releasing Button A applies the highlighted skill right away (no extra confirm key needed).
/// - Tapping Button B -> `confirmPreviewSelection()` collapses the preview strip while keeping the active skill locked
///   (or jumps straight to the first skill if currently on raw dictation with the strip closed).
/// - Manually selected skills bypass the short-utterance length threshold.
public struct DictationSkillSelector: Equatable, Sendable {
    public let options: [QuickSkillOption]
    public private(set) var confirmedOption: QuickSkillOption
    public private(set) var previewIndex: Int?
    public private(set) var wasManuallyConfirmed: Bool

    public init(
        voiceSkills: [VoiceSkill],
        initialMatchedSkill: VoiceSkill? = nil
    ) {
        var ringSkills = voiceSkills.filter(\.includeInQuickSwitch)
        if ringSkills.isEmpty {
            ringSkills = voiceSkills
        }
        if let matched = initialMatchedSkill,
           !ringSkills.contains(where: { $0.id == matched.id }) {
            ringSkills.insert(matched, at: 0)
        }

        self.options = [.rawDictation] + ringSkills.map { .skill($0) }
        if let matched = initialMatchedSkill {
            self.confirmedOption = .skill(matched)
        } else {
            self.confirmedOption = .rawDictation
        }
        self.previewIndex = nil
        self.wasManuallyConfirmed = false
    }

    /// Use the quick picker's ring, but start in free instruction mode unless explicitly preselected.
    public static func mouthpiece(voiceSkills: [VoiceSkill], matched: VoiceSkill? = nil,
                                  preselected: Self? = nil) -> Self {
        var selector = preselected ?? Self(voiceSkills: voiceSkills, initialMatchedSkill: matched)
        if preselected == nil { selector.confirmedOption = .rawDictation }
        selector.collapsePreviewKeepingSelection()
        return selector
    }

    /// Button C: immediately advances to the next option and applies it (`confirmedOption` + `wasManuallyConfirmed`),
    /// while keeping the bottom preview marquee open so releasing Button A directly uses the highlighted skill.
    public mutating func cycleNext(steps: Int = 1) {
        guard options.count > 1, steps > 0 else { return }
        let current = previewIndex ?? options.firstIndex(of: confirmedOption) ?? 0
        let nextIdx = (current + steps % options.count) % options.count
        previewIndex = nextIdx
        confirmedOption = options[nextIdx]
        wasManuallyConfirmed = true
    }

    /// Button B: collapses the preview marquee while keeping the highlighted skill locked,
    /// or immediately activates the first skill (`options[1]`) if tapped directly from `.rawDictation`.
    public mutating func confirmPreviewSelection() {
        if let idx = previewIndex, options.indices.contains(idx) {
            confirmedOption = options[idx]
            previewIndex = nil
            wasManuallyConfirmed = true
            return
        }

        if confirmedOption == .rawDictation && options.count > 1 {
            confirmedOption = options[1]
        }
        wasManuallyConfirmed = true
    }

    /// Collapses the floating preview strip (`previewIndex = nil`) while preserving the active
    /// `confirmedOption` and `wasManuallyConfirmed` state when transitioning from the
    /// pre-selection capsule directly into active dictation.
    public mutating func collapsePreviewKeepingSelection() {
        previewIndex = nil
    }

    /// The skill that takes effect when dictation finishes (`nil` means raw dictation).
    public var effectiveSkillForFinish: VoiceSkill? {
        confirmedOption.skill
    }

    /// Evaluates whether the final transcript should run through `SkillRewriteService`.
    /// Manually confirmed skills always bypass short-utterance length restrictions.
    public func shouldTriggerRewrite(transcript: String) -> Bool {
        guard let skill = confirmedOption.skill else {
            return false
        }
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return false
        }
        if wasManuallyConfirmed {
            return true
        }
        return SkillMatcher.shouldTriggerRewrite(skill: skill, transcript: trimmed)
    }

    /// Label to display on the HUD capsule for the confirmed skill state.
    public var hudConfirmedSkillLabel: String? {
        if wasManuallyConfirmed {
            return confirmedOption.compactBadgeLabel
        }
        if let skill = confirmedOption.skill {
            return skill.isGlobalSkill ? "🌐 \(skill.name)" : "⚡ \(skill.name)"
        }
        return nil
    }

    /// Builds a compact centered pill strip around `previewIndex` for HUD marquee display.
    /// Returns `nil` when the preview ring is not open.
    public func hudPreviewPills(maxVisible: Int = 3) -> [HUDQuickSkillPill]? {
        guard let pIdx = previewIndex, options.indices.contains(pIdx) else {
            return nil
        }

        let count = options.count
        let visibleCount = min(max(1, maxVisible), count)
        let indices: [Int]
        if count <= visibleCount {
            indices = Array(0..<count)
        } else {
            // Keep previewed item near the left-center (index 1 of 4) so users see both previous and upcoming skills
            let leading = 1
            indices = (0..<visibleCount).map { step in
                (pIdx - leading + step + count) % count
            }
        }

        return indices.map { idx in
            let opt = options[idx]
            return HUDQuickSkillPill(
                id: opt.id,
                title: opt.displayName,
                iconName: opt.iconName,
                isRawDictation: (opt == .rawDictation),
                isGlobalSkill: (opt.skill?.isGlobalSkill == true),
                isPreviewHighlighted: (idx == pIdx),
                isCurrentlyConfirmed: (opt == confirmedOption)
            )
        }
    }
}

/// 0ms `.trigger`-driven gesture tracker for chorded Button C / Button B skill switching
/// while holding Button A during dictation:
/// - Every physical press of Button C advances strictly 1 skill at 0ms (instant-apply on A release),
///   supporting slow taps, heavy presses (`.longStart`), and rapid multi-taps (`.double` / onboard `⌘Z`)
///   with exact 1:1 physical tap accounting.
/// - Button B confirms/collapses the preview strip at 0ms idempotently.
public struct ChordedSkillGestureTracker: Equatable, Sendable {
    public var doubleTapWindow: TimeInterval

    private var pendingTriggerCount: Int = 0
    private var lastCTriggerTime: TimeInterval? = nil
    private var bConfirmHandledOnTrigger: Bool = false

    public init(doubleTapWindow: TimeInterval = 0.36) {
        self.doubleTapWindow = doubleTapWindow
    }

    public mutating func reset() {
        pendingTriggerCount = 0
        lastCTriggerTime = nil
        bConfirmHandledOnTrigger = false
    }

    /// Processes a chord companion button gesture (`buttonC` or `buttonB`) against `selector`.
    /// Returns `true` when `selector` was updated and HUD should refresh.
    @discardableResult
    public mutating func handle(
        button: ScepterHardwareButton,
        gesture: ScepterHardwareGesture,
        now: TimeInterval,
        selector: inout DictationSkillSelector
    ) -> Bool {
        switch button {
        case .buttonC:
            switch gesture {
            case .trigger:
                selector.cycleNext()
                if let last = lastCTriggerTime, (now - last) <= doubleTapWindow {
                    pendingTriggerCount += 1
                } else {
                    pendingTriggerCount = 1
                }
                lastCTriggerTime = now
                return true

            case .single, .longStart:
                if pendingTriggerCount >= 1 {
                    pendingTriggerCount -= 1
                    if pendingTriggerCount == 0 {
                        lastCTriggerTime = nil
                    }
                    return false
                }
                selector.cycleNext()
                return true

            case .double:
                if pendingTriggerCount >= 2 {
                    pendingTriggerCount -= 2
                    if pendingTriggerCount == 0 {
                        lastCTriggerTime = nil
                    }
                    return false
                } else if pendingTriggerCount == 1 {
                    selector.cycleNext()
                    pendingTriggerCount = 0
                    lastCTriggerTime = nil
                    return true
                } else {
                    // Keyboard fallback onboard double-tap C emits a single ⌘Z with 0 prior triggers -> advance 2 steps.
                    selector.cycleNext()
                    selector.cycleNext()
                    lastCTriggerTime = nil
                    return true
                }

            case .longEnd:
                return false
            }

        case .buttonB:
            switch gesture {
            case .trigger:
                selector.confirmPreviewSelection()
                bConfirmHandledOnTrigger = true
                return true

            case .single, .longStart:
                if bConfirmHandledOnTrigger {
                    bConfirmHandledOnTrigger = false
                    return false
                }
                selector.confirmPreviewSelection()
                return true

            case .double:
                if !bConfirmHandledOnTrigger && (selector.previewIndex != nil || !selector.wasManuallyConfirmed) {
                    selector.confirmPreviewSelection()
                    return true
                }
                bConfirmHandledOnTrigger = false
                return false

            case .longEnd:
                return false
            }

        case .buttonA, .wheel:
            return false
        }
    }
}
