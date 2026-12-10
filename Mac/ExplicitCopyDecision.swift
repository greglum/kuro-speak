import Foundation

extension MacDictation {
    struct ExplicitCopyDecision: Equatable { let clearPending: Bool; let status: String; let hudPhase: DictationHUDState.Phase; let announcement: String }

    static let onClipboardNote = "Transcript is on this Mac’s clipboard."

    static func resolveExplicitCopy(copied: Bool, clearRecovery: Bool, pendingText: String?, currentStatus: String) -> ExplicitCopyDecision {
        let message = copied ? "Transcript copied" : "Could not copy the transcript."
        if copied && clearRecovery {
            return .init(clearPending: true, status: message, hudPhase: .delivered(message: "Copied"), announcement: message)
        }
        if let pendingText {
            // A history copy clears the clipboard even when it fails, so the kept status must stop claiming it.
            let kept = currentStatus.replacingOccurrences(of: onClipboardNote, with: "Transcript ready to copy.")
            let recoveryStatus = clearRecovery ? message : kept
            return .init(clearPending: false, status: recoveryStatus, hudPhase: .recovery(status: recoveryStatus, preview: pendingText),
                         announcement: clearRecovery ? message : copied ? "History transcript copied" : "Could not copy the history transcript.")
        }
        return .init(clearPending: false, status: message, hudPhase: copied ? .delivered(message: "Copied") : .error(message: message), announcement: message)
    }
}
