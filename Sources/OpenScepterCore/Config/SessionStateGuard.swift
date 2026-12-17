import Foundation

public enum MenuBarVisualState: Equatable, Sendable {
    case idle
    case paused
    case needsPermission
    case dictation
    case mouthpiece
    case processing

    public var isActiveSession: Bool {
        self == .dictation || self == .mouthpiece || self == .processing
    }
}

/// Pure, unit-testable state transition guard ensuring background 0.6s permission polling
/// or configuration refreshes never clobber an active dictation/mouthpiece/processing session,
/// and validating streaming partial/error callbacks strictly by unique session UUID.
public enum SessionStateGuard {
    public static func resolvedIdleMenuBarState(
        current: MenuBarVisualState,
        activeRecordingSessionID: UUID?,
        isAccessibilityAuthorized: Bool,
        isEnabled: Bool,
        forceExitActiveSession: Bool = false
    ) -> MenuBarVisualState {
        if !forceExitActiveSession && (activeRecordingSessionID != nil || current.isActiveSession) {
            return current
        }
        if !isAccessibilityAuthorized {
            return .needsPermission
        }
        if !isEnabled {
            return .paused
        }
        return .idle
    }

    public static func shouldAcceptStreamingCallback(
        callbackSessionID: UUID,
        activeRecordingSessionID: UUID?
    ) -> Bool {
        activeRecordingSessionID == callbackSessionID
    }
}
