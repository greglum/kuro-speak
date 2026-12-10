import Foundation

enum DictationError: LocalizedError {
    case microphoneDenied, microphoneUnavailable, microphoneInterrupted, modelUnavailable, emptyRecording
    case sharedContainerUnavailable

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            #if os(macOS)
            "Allow microphone access in System Settings, then try again."
            #else
            "Allow microphone access in Settings, then try again."
            #endif
        case .microphoneUnavailable: "No microphone is available."
        case .microphoneInterrupted: "The microphone stopped. Start a new recording."
        case .modelUnavailable: "On-device transcription is unavailable for this language on this device."
        case .emptyRecording: "No speech was recognized. Try again."
        case .sharedContainerUnavailable: "Keyboard sharing is unavailable. Check the app group and signing."
        }
    }
}
