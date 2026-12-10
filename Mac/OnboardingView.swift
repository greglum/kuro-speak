import Shelfwake
import SwiftUI

@MainActor
struct OnboardingView: View {
    static let windowSize = NSSize(width: 560, height: 500)

    @Bindable var settings: MacSettings
    let permissions: PermissionMonitor
    var shortcutError: @MainActor () -> String? = { nil }
    let onComplete: @MainActor () -> Void

    @State private var step = Step.permissions
    @State private var microphoneError = false
    @State private var accessibilityError = false
    @State private var clipboardError = false
    @State private var assetState: SpeechAssetState?
    @State private var downloadError: String?
    @State private var downloadTask: Task<Void, Never>?
    @State private var isCancelling = false
    @State private var scratchpad = ""
    @FocusState private var scratchpadFocused: Bool

    private static let microphoneFallback = "Open System Settings and go to Privacy & Security > Microphone."
    private static let accessibilityFallback = "Open System Settings and go to Privacy & Security > Accessibility."
    private static let clipboardFallback = "Open System Settings and go to Privacy & Security."
    private static let readyText = "Ready for offline dictation"

    private enum Step: Int {
        case permissions = 1, preferences, practice

        var title: String {
            switch self {
            case .permissions: "Permissions & Privacy"
            case .preferences: "Language, Shortcut & Clipboard"
            case .practice: "Try It Now"
            }
        }
    }

    private var locale: Locale { Locale(identifier: settings.localeIdentifier) }

    private var shortcut: String {
        DictationShortcut(keyCode: settings.shortcutKeyCode, carbonModifiers: settings.shortcutModifiers).displayString
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Step \(step.rawValue) of 3")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(step.title)
                .font(.title)
                .accessibilityAddTraits(.isHeader)
            if step == .practice {
                practice
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if step == .permissions { permissionCards } else { preferences }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(2)
                }
            }
            Divider()
            HStack {
                Button("Skip for now", action: finish)
                Spacer()
                if let previous = Step(rawValue: step.rawValue - 1) {
                    Button("Back") { step = previous }
                }
                if let next = Step(rawValue: step.rawValue + 1) {
                    Button("Continue") { step = next }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(action: finish) {
                        Text("Finish Setup")
                            .foregroundStyle(KuroDesign.primaryForeground)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .shelfwakeTint()
        .padding(24)
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .onAppear { permissions.startMonitoring() }
        .onDisappear {
            permissions.stopMonitoring()
            cancelDownload()
        }
        .onChange(of: step) { announceForVoiceOver("Step \(step.rawValue) of 3, \(step.title)") }
        .onChange(of: microphoneError) { if microphoneError { announceForVoiceOver(Self.microphoneFallback) } }
        .onChange(of: accessibilityError) { if accessibilityError { announceForVoiceOver(Self.accessibilityFallback) } }
        .onChange(of: clipboardError) { if clipboardError { announceForVoiceOver(Self.clipboardFallback) } }
        .onChange(of: downloadError) { if let downloadError { announceForVoiceOver(downloadError) } }
        // Medium priority, so a status check on arrival does not cut off the step title.
        .onChange(of: assetState) { if assetState == .installed { announceForVoiceOver(Self.readyText, priority: .medium) } }
        .onChange(of: locale) {
            assetState = nil
            downloadError = nil
            cancelDownload()
        }
    }

    private var permissionCards: some View {
        Group {
            Text("Your audio stays on this Mac. Transcription runs on-device, without the cloud. Dictation history stays in memory unless you turn on saving to disk.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            GroupBox("Microphone") {
                VStack(alignment: .leading, spacing: 8) {
                    switch permissions.microphone {
                    case .granted:
                        Label("Access granted", systemImage: "checkmark.circle").foregroundStyle(KuroDesign.successTint)
                    case .notDetermined:
                        Text("Allow microphone access to dictate.")
                        Button("Grant Access") { Task { await permissions.requestMicrophoneAccessAnnounced() } }
                            .accessibilityLabel("Grant Microphone access")
                    case .denied, .restricted:
                        Text(permissions.microphone == .denied ? "Access denied" : "Access restricted")
                        Button("Open System Settings") {
                            microphoneError = !permissions.openMicrophoneSettings()
                        }
                        .accessibilityLabel("Open Microphone System Settings")
                        if microphoneError {
                            Text(Self.microphoneFallback)
                                .foregroundStyle(KuroDesign.errorTint)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("Accessibility") {
                VStack(alignment: .leading, spacing: 8) {
                    if permissions.accessibilityGranted {
                        Label("Access granted", systemImage: "checkmark.circle").foregroundStyle(KuroDesign.successTint)
                    } else {
                        Text("Allow Accessibility access to insert dictated text into apps.")
                        HStack {
                            Button("Prompt for Access") { permissions.promptAccessibilityAccess() }
                                .accessibilityLabel("Prompt for Accessibility access")
                            Button("Open System Settings") {
                                accessibilityError = !permissions.openAccessibilitySettings()
                            }
                            .accessibilityLabel("Open Accessibility System Settings")
                        }
                        if accessibilityError {
                            Text(Self.accessibilityFallback)
                                .foregroundStyle(KuroDesign.errorTint)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if permissions.secureInputActive {
                Label("Secure Input is active. Close the secure field or app before using the shortcut.", systemImage: "lock")
                    .foregroundStyle(KuroDesign.warningTint)
            }
        }
    }

    private var preferences: some View {
        Group {
            GroupBox("Speech Language") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier)
                    assetControls
                    if let downloadError {
                        Text(downloadError).foregroundStyle(KuroDesign.errorTint)
                    }
                    Text("To dictate in another language, choose it in Settings → Audio & Language.").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .task(id: downloadTask == nil ? locale : nil) {
                    guard downloadTask == nil else { return }
                    let checkedLocale = locale
                    while !Task.isCancelled {
                        let status = await SpeechAssets.status(for: checkedLocale)
                        guard !Task.isCancelled, downloadTask == nil, checkedLocale == locale else { return }
                        assetState = status
                        if case .installed = status { downloadError = nil }
                        guard case .downloading = status else { return }
                        do { try await Task.sleep(for: .seconds(1)) }
                        catch { return }
                    }
                }
            }
            GroupBox("Dictation Shortcut") {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("Current shortcut", value: shortcut)
                    if let error = shortcutError() {
                        Text("\(error) Choose another shortcut in Settings.").foregroundStyle(KuroDesign.warningTint)
                    }
                    Picker("Shortcut behavior", selection: $settings.triggerModeRawValue) {
                        Text("Toggle").tag(DictationTriggerMode.toggle.rawValue)
                        Text("Hold to Talk").tag(DictationTriggerMode.hold.rawValue)
                    }
                    .pickerStyle(.segmented)
                    Text("In Toggle mode, press once to start and again to finish. In Hold to Talk, hold for at least 250 ms and release to finish. A shorter press acts as a toggle.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            GroupBox("Clipboard") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Restore clipboard after pasting", isOn: $settings.restoreClipboardAfterPaste)
                    if settings.restoreClipboardAfterPaste {
                        switch permissions.clipboardRestore {
                        case .alwaysAllow: Text("Clipboard access is allowed.").foregroundStyle(.secondary)
                        case .askOrDefault:
                            Text("Skipped until you allow clipboard access.").foregroundStyle(.secondary)
                            Button("Request Access") { permissions.requestClipboardRestoreAccess() }
                                .accessibilityLabel("Request Clipboard access")
                        case .denied:
                            Text("Clipboard access is denied.").foregroundStyle(KuroDesign.warningTint)
                            Button("Open System Settings") { clipboardError = !permissions.openPrivacySettings() }
                                .accessibilityLabel("Open Clipboard System Settings")
                            if clipboardError {
                                Text(Self.clipboardFallback).foregroundStyle(KuroDesign.errorTint)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var assetControls: some View {
        switch assetState {
        case nil: ProgressView("Checking speech language…")
        case .unsupported: Text("This language is unavailable for on-device dictation.").foregroundStyle(KuroDesign.warningTint)
        case .installed: Label(Self.readyText, systemImage: "checkmark.circle").foregroundStyle(KuroDesign.successTint)
        case .notInstalled: Button("Download", action: startDownload)
        case .downloading(let progress):
            if downloadTask == nil {
                ProgressView("Downloading speech files…")
            } else {
                ProgressView(isCancelling ? "Cancelling download…" : "Downloading speech files…", value: progress)
                Button("Cancel") {
                    guard downloadTask != nil else { return }
                    cancelDownload(); announceForVoiceOver("Download cancellation requested")
                }.disabled(isCancelling)
            }
        }
    }

    private var practice: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let error = shortcutError() {
                Text("\(error) Choose another shortcut in Settings.").foregroundStyle(KuroDesign.warningTint)
            } else {
                Text("Use \(shortcut) to dictate a few words here.").foregroundStyle(.secondary)
            }
            TextEditor(text: $scratchpad)
                .accessibilityLabel("Dictation scratchpad")
                .focused($scratchpadFocused)
                .padding(6)
                .border(.secondary.opacity(0.35))
        }
        .task { scratchpadFocused = true }
    }

    private func startDownload() {
        guard downloadTask == nil else { return }
        let requestedLocale = locale
        downloadError = nil
        assetState = .downloading(0)
        downloadTask = Task {
            defer {
                downloadTask = nil
                isCancelling = false
            }
            do {
                _ = try await SpeechAssets.ensureInstalled(locale: requestedLocale) { progress in
                    guard !isCancelling, requestedLocale == locale else { return }
                    assetState = .downloading(progress)
                }
                try Task.checkCancellation()
                if requestedLocale == locale { assetState = .installed }
            } catch {
                guard requestedLocale == locale else { return }
                assetState = .notInstalled
                if !Task.isCancelled {
                    downloadError = "Couldn’t download the speech files. \(error.localizedDescription)"
                }
            }
        }
    }

    private func cancelDownload() {
        guard let downloadTask else { return }
        isCancelling = true
        downloadTask.cancel()
    }

    private func finish() {
        settings.onboardingCompleted = true
        onComplete()
    }
}
