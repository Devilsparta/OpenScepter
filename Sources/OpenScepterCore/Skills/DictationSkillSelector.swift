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
            return "⚡ \(skill.name)"
        }
    }
}

public struct HUDQuickSkillPill: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let iconName: String
    public let isRawDictation: Bool
    public let isPreviewHighlighted: Bool
    public let isCurrentlyConfirmed: Bool

    public init(
        id: String,
        title: String,
        iconName: String,
        isRawDictation: Bool,
        isPreviewHighlighted: Bool,
        isCurrentlyConfirmed: Bool
    ) {
        self.id = id
        self.title = title
        self.iconName = iconName
        self.isRawDictation = isRawDictation
        self.isPreviewHighlighted = isPreviewHighlighted
        self.isCurrentlyConfirmed = isCurrentlyConfirmed
    }
}

/// Deterministic state machine for live chorded skill switching while holding Button A during dictation:
/// - Single-tap Button C -> `cycleNext()` highlights the next candidate skill in a floating preview strip.
/// - Single-tap Button B or Double-tap Button C -> `confirmPreviewSelection()` locks the highlighted skill.
/// - Releasing Button A without confirming keeps `confirmedOption` unchanged (accidental-tap safe).
/// - Manually confirmed skills bypass the short-utterance length threshold.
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

    /// Single-tap Button C: opens the preview ring directly on the NEXT option after `confirmedOption`,
    /// or advances `previewIndex` cyclically if already open.
    public mutating func cycleNext() {
        guard options.count > 1 else { return }
        if let currentPreview = previewIndex {
            previewIndex = (currentPreview + 1) % options.count
        } else {
            let currentConfirmedIndex = options.firstIndex(of: confirmedOption) ?? 0
            previewIndex = (currentConfirmedIndex + 1) % options.count
        }
    }

    /// Single-tap Button B or Double-tap Button C: confirms the currently previewed option.
    /// If the user confirmed directly without tapping C first:
    /// - when currently `.rawDictation` and skills exist, selects the first skill (`options[1]`);
    /// - otherwise confirms & locks the current `confirmedOption`.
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
            return "⚡ \(skill.name)"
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
                isPreviewHighlighted: (idx == pIdx),
                isCurrentlyConfirmed: (opt == confirmedOption)
            )
        }
    }
}

/// 0ms `.trigger`-driven gesture tracker for chorded Button C / Button B skill switching
/// while holding Button A during dictation (eliminates 250ms `.single` delay, handles heavy
/// `.longStart` presses on C/B, and accurately restores pre-double-tap snapshots on C `.double`).
public struct ChordedSkillGestureTracker: Equatable, Sendable {
    public var doubleTapWindow: TimeInterval

    private var snapshotBeforeCTapSequence: DictationSkillSelector? = nil
    private var lastCTriggerTime: TimeInterval? = nil
    private var cCycleHandledOnTrigger: Bool = false
    private var bConfirmHandledOnTrigger: Bool = false

    public init(doubleTapWindow: TimeInterval = 0.36) {
        self.doubleTapWindow = doubleTapWindow
    }

    public mutating func reset() {
        snapshotBeforeCTapSequence = nil
        lastCTriggerTime = nil
        cCycleHandledOnTrigger = false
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
                let isSecondRapidTap = lastCTriggerTime.map { (now - $0) <= doubleTapWindow } ?? false
                if !isSecondRapidTap {
                    snapshotBeforeCTapSequence = selector
                    selector.cycleNext()
                    lastCTriggerTime = now
                    cCycleHandledOnTrigger = true
                    return true
                } else {
                    // Second rapid tap of a potential double-tap: keep original snapshot & do NOT advance yet.
                    lastCTriggerTime = now
                    cCycleHandledOnTrigger = false
                    return false
                }

            case .single, .longStart:
                if cCycleHandledOnTrigger {
                    cCycleHandledOnTrigger = false
                    return false
                }
                selector.cycleNext()
                return true

            case .double:
                if let snap = snapshotBeforeCTapSequence {
                    selector = snap
                }
                selector.confirmPreviewSelection()
                snapshotBeforeCTapSequence = nil
                cCycleHandledOnTrigger = false
                lastCTriggerTime = nil
                return true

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
                if !bConfirmHandledOnTrigger && !selector.wasManuallyConfirmed {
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
