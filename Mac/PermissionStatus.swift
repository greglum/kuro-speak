import AppKit
import ApplicationServices
import AVFoundation
import Carbon
import Foundation
import Observation

enum MicrophonePermissionState: Sendable, Equatable {
    case notDetermined, granted, denied, restricted
}

enum ClipboardRestorePermissionState: Sendable, Equatable {
    case alwaysAllow, askOrDefault, denied
}

@MainActor @Observable final class PermissionMonitor {
    private(set) var microphone = PermissionMonitor.readMicrophone()
    private(set) var accessibilityGranted = AXIsProcessTrusted()
    private(set) var clipboardRestore = PermissionMonitor.readClipboardRestore()
    private(set) var secureInputActive = IsSecureEventInputEnabled()

    @ObservationIgnored private var monitoringCount = 0
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    var isMonitoring: Bool { refreshTask != nil }

    func startMonitoring() {
        monitoringCount += 1
        if refreshTask != nil {
            refresh()
            return
        }
        for (center, name) in [
            (NotificationCenter.default, NSApplication.didBecomeActiveNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.didActivateApplicationNotification)
        ] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            observers.append((center, token))
        }
        refresh()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(1500)) }
                catch { return }
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }

    func stopMonitoring() {
        guard monitoringCount > 0 else { return }
        monitoringCount -= 1
        guard monitoringCount == 0 else { return }
        stopAllMonitoring()
    }

    func stopAllMonitoring() {
        monitoringCount = 0
        refreshTask?.cancel()
        refreshTask = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    isolated deinit { stopAllMonitoring() }

    func refresh() {
        microphone = Self.readMicrophone()
        accessibilityGranted = AXIsProcessTrusted()
        clipboardRestore = Self.readClipboardRestore()
        secureInputActive = IsSecureEventInputEnabled()
    }

    func requestMicrophoneAccess() async -> Bool {
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        refresh()
        return granted
    }

    /// For the Settings and Setup Guide buttons, whose result is otherwise only shown.
    func requestMicrophoneAccessAnnounced() async {
        let granted = await requestMicrophoneAccess()
        announceForVoiceOver(granted ? "Microphone access granted" : "Microphone access not granted")
    }

    func promptAccessibilityAccess() {
        // The SDK imports the Objective-C prompt key as a mutable global.
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        refresh()
    }

    /// Call only from an explicit Onboarding or Settings action. Reading can prompt the user.
    func requestClipboardRestoreAccess() {
        _ = NSPasteboard.general.string(forType: .string)
        refresh()
    }

    @discardableResult func openMicrophoneSettings() -> Bool {
        openSettings("Privacy_Microphone")
    }

    @discardableResult func openAccessibilitySettings() -> Bool {
        openSettings("Privacy_Accessibility")
    }

    @discardableResult func openPrivacySettings() -> Bool {
        openSettings("Privacy")
    }

    @discardableResult private func openSettings(_ pane: String) -> Bool {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return false }
        return NSWorkspace.shared.open(url)
    }

    private static func readMicrophone() -> MicrophonePermissionState {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined: .notDetermined
        case .authorized: .granted
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .restricted
        }
    }

    private static func readClipboardRestore() -> ClipboardRestorePermissionState {
        switch NSPasteboard.general.accessBehavior {
        case .alwaysAllow: .alwaysAllow
        case .default, .ask: .askOrDefault
        case .alwaysDeny: .denied
        @unknown default: .denied
        }
    }
}
