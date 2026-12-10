import Foundation

extension MacDictation {
    struct ExplicitCopyDecision: Equatable { let clearPending: Bool; let status: String; let hudPhase: DictationHUDState.Phase; let announcement: String }

    static func resolveExplicitCopy(copied: Bool, clearRecovery: Bool, pendingText: String?, currentStatus: String) -> ExplicitCopyDecision {
        let message = copied ? "Transcript copied" : "Could not copy the transcript."
        if copied && clearRecovery {
            return .init(clearPending: true, status: message, hudPhase: .delivered(message: "Copied"), announcement: message)
        }
        if let pendingText {
            let recoveryStatus = clearRecovery ? message : currentStatus
            return .init(clearPending: false, status: recoveryStatus, hudPhase: .recovery(status: recoveryStatus, preview: pendingText), announcement: message)
        }
        return .init(clearPending: false, status: message, hudPhase: copied ? .delivered(message: "Copied") : .error(message: message), announcement: message)
    }
}
