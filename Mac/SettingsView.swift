import Foundation
import SwiftUI

private enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "General"
    case audioLanguage = "Audio & Language"
    case textDictionary = "Text & Dictionary"
    case historyPrivacy = "History & Privacy"
    case permissions = "Permissions"

    var id: Self { self }
    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .audioLanguage: "mic.and.signal.meter"
        case .textDictionary: "textformat.abc"
        case .historyPrivacy: "clock.arrow.trianglehead.counterclockwise.rotate.90"
        case .permissions: "lock.shield"
        }
    }
}

@MainActor
struct SettingsView: View {
    let settings: MacSettings
    let history: DictationHistory
    let permissions: PermissionMonitor
    let onShortcutChange: @MainActor (DictationShortcut) -> String?
    let onTriggerModeChange: @MainActor (DictationTriggerMode) -> Void
    let onCopyHistory: @MainActor (String) -> Void
    let onOpenOnboarding: @MainActor () -> Void

    @State private var selection: SettingsSection? = .general
    @State private var launchAtLogin = false
    @State private var launchAtLoginError: String?
    @State private var inputDevices: [AudioInputDevice] = []
    @State private var locales: [SpeechLocaleInfo] = []
    @State private var activeCanonicalLocaleID: String?
    @State private var localeTask: Task<Void, Never>?
    @State private var localeLoadToken = UUID()
    @State private var downloadTask: Task<Void, Never>?
    @State private var downloadToken: UUID?
    @State private var downloadingLocaleID: String?
    @State private var downloadProgress: Double = 0
    @State private var localeError: String?
    @State private var historySearch = ""
    @State private var permissionsError: String?

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $selection) { section in
                Label(section.rawValue, systemImage: section.systemImage).tag(section)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 230)
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 680, minHeight: 460)
        .onAppear { launchAtLogin = settings.launchAtLoginEnabled; permissions.startMonitoring() }
        .onDisappear { permissions.stopMonitoring(); cancelLocaleTasks() }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selection ?? .general {
        case .general: generalSection
        case .audioLanguage: audioLanguageSection
        case .textDictionary: textDictionarySection
        case .historyPrivacy: historyPrivacySection
        case .permissions: permissionsSection
        }
    }

    private var generalSection: some View {
        @Bindable var s = settings
        let shortcut = Binding(
            get: { DictationShortcut(keyCode: settings.shortcutKeyCode, carbonModifiers: settings.shortcutModifiers) },
            set: { settings.shortcutKeyCode = $0.keyCode; settings.shortcutModifiers = $0.carbonModifiers }
        )
        let triggerMode = Binding(
            get: { DictationTriggerMode(rawValue: settings.triggerModeRawValue) ?? .toggle },
            set: { settings.triggerModeRawValue = $0.rawValue; onTriggerModeChange($0) }
        )
        let loginToggle = Binding(
            get: { launchAtLogin },
            set: { enabled in
                do { try settings.setLaunchAtLogin(enabled); launchAtLoginError = nil }
                catch { launchAtLoginError = error.localizedDescription }
                launchAtLogin = settings.launchAtLoginEnabled
            }
        )
        return Form {
            Section("Dictation Shortcut") {
                LabeledContent("Shortcut") { ShortcutRecorderField(shortcut: shortcut, onChange: onShortcutChange) }
                Picker("Trigger Mode", selection: triggerMode) {
                    Text("Toggle").tag(DictationTriggerMode.toggle)
                    Text("Hold").tag(DictationTriggerMode.hold)
                }
                .pickerStyle(.segmented)
                Text("Hold mode stops on release after ≥ 250 ms; a quick tap (< 250 ms) falls back to toggle.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Behavior") {
                Toggle("Launch at login", isOn: loginToggle)
                if let launchAtLoginError { Text(launchAtLoginError).font(.caption).foregroundStyle(.red) }
                Toggle("Show live transcript in HUD", isOn: $s.showLivePreviewInHUD)
            }
            Section("Setup") { Button("Open Setup Guide", action: onOpenOnboarding) }
        }
        .formStyle(.grouped)
    }

    private var audioLanguageSection: some View {
        @Bindable var s = settings
        return Form {
            Section("Microphone") {
                HStack {
                    Picker("Input Device", selection: $s.preferredInputDeviceUID) {
                        Text("System Default").tag(String?.none)
                        if let uid = settings.preferredInputDeviceUID, !inputDevices.contains(where: { $0.id == uid }) {
                            Text("Disconnected Microphone").tag(Optional.some(uid))
                        }
                        ForEach(inputDevices) { Text($0.name).tag(Optional.some($0.id)) }
                    }
                    Button("Refresh") { inputDevices = AudioInputDevices.availableDevices() }
                }
            }
            Section("Dictation Language") {
                if let localeError { Text(localeError).font(.caption).foregroundStyle(.red) }
                if locales.isEmpty {
                    Text("Loading supported on-device languages…").foregroundStyle(.secondary)
                } else {
                    ForEach(locales) { localeRow($0) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { inputDevices = AudioInputDevices.availableDevices(); refreshLocales() }
        .onDisappear { cancelLocaleTasks() }
    }

    private func localeRow(_ info: SpeechLocaleInfo) -> some View {
        let isActive = info.id == (activeCanonicalLocaleID ?? settings.localeIdentifier)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(info.displayName)
                    if isActive { statusPill("Active", color: .accentColor) }
                    if info.isInstalled { statusPill("Installed", color: .green) }
                }
                Text(info.id).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if downloadingLocaleID == info.id {
                ProgressView(value: downloadProgress, total: 1.0).frame(width: 90)
                Text("\(Int((downloadProgress * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button("Cancel") { cancelLocaleDownload() }
            } else {
                if !isActive { Button("Use") { settings.localeIdentifier = info.id; activeCanonicalLocaleID = info.id } }
                if info.isInstalled && !isActive {
                    Button("Release") { startLocaleRelease(for: info) }
                } else if !info.isInstalled {
                    Button("Download") { startLocaleDownload(for: info) }
                }
            }
        }
    }

    private var textDictionarySection: some View {
        @Bindable var s = settings
        return Form {
            Section("Transcript Cleanup") {
                Toggle("Remove filler words", isOn: $s.removeFillers)
                Toggle("Capitalize sentences", isOn: $s.capitalizeSentences)
                Toggle("Experimental on-device AI cleanup", isOn: $s.experimentalAICleanupEnabled)
                Label(
                    TranscriptRewriter.isAvailable ? "On-device model available." : "On-device model unavailable on this Mac.",
                    systemImage: TranscriptRewriter.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(.caption).foregroundStyle(TranscriptRewriter.isAvailable ? .green : .orange)
                Text("Zero-cloud: runs strictly on-device. Adjusts only punctuation and capitalization while preserving every word, number, path, and identifier.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Custom Vocabulary & Snippets") {
                if settings.dictionaryRules.isEmpty {
                    Text("No custom vocabulary or snippet rules yet.").foregroundStyle(.secondary)
                } else {
                    ForEach($s.dictionaryRules) { $rule in dictionaryRuleRow($rule) }
                }
                Button("Add Rule") { settings.dictionaryRules.append(DictionaryRule(trigger: "", replacement: "")) }
            }
        }
        .formStyle(.grouped)
    }

    private func dictionaryRuleRow(_ rule: Binding<DictionaryRule>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("", isOn: rule.enabled).labelsHidden()
                TextField("Spoken trigger", text: rule.trigger)
                TextField("Replacement", text: rule.replacement, axis: .vertical).lineLimit(rule.wrappedValue.isSnippet ? 2...5 : 1...1)
                Button(role: .destructive) {
                    let id = rule.wrappedValue.id; settings.dictionaryRules.removeAll { $0.id == id }
                } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).accessibilityLabel("Delete rule")
            }
            HStack(spacing: 16) {
                Toggle("Multiline snippet", isOn: rule.isSnippet)
                Toggle("Case sensitive", isOn: rule.caseSensitive)
            }.font(.caption)
        }.padding(.vertical, 2)
    }

    private var historyPrivacySection: some View {
        @Bindable var s = settings
        let delayRange = MacSettings.clipboardRestoreDelayRange
        let saveHistory = Binding(
            get: { settings.saveHistoryToDisk },
            set: { settings.saveHistoryToDisk = $0; history.setDiskPersistenceEnabled($0) }
        )
        let delayDouble = Binding(
            get: { Double(settings.clipboardRestoreDelayMs) },
            set: { settings.clipboardRestoreDelayMs = Int($0.rounded()) }
        )
        return Form {
            Section("Privacy") {
                Text("Zero-cloud: audio, speech recognition, and transcript cleanup never leave your Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Save history across restarts", isOn: saveHistory)
            }
            Section("Clipboard Restore") {
                Toggle("Restore clipboard after paste", isOn: $s.restoreClipboardAfterPaste)
                HStack {
                    Slider(value: delayDouble, in: Double(delayRange.lowerBound)...Double(delayRange.upperBound), step: 50) { Text("Restore Delay") }
                    Stepper("\(settings.clipboardRestoreDelayMs) ms", value: $s.clipboardRestoreDelayMs, in: delayRange, step: 50).fixedSize()
                }.disabled(!settings.restoreClipboardAfterPaste)
                LabeledContent("Clipboard Access") {
                    HStack(spacing: 8) {
                        statusPill(clipboardState.text, color: clipboardState.color)
                        if permissions.clipboardRestore == .askOrDefault {
                            Button("Request Access") { permissions.requestClipboardRestoreAccess() }
                        } else if permissions.clipboardRestore == .denied {
                            Button("Open Privacy Settings") { openSettings(permissions.openPrivacySettings()) }
                        }
                    }
                }
                if let permissionsError { Text(permissionsError).font(.caption).foregroundStyle(.red) }
            }
            Section("Recent History") {
                HStack {
                    TextField("Search history", text: $historySearch)
                    Button("Clear All", role: .destructive) { history.clear() }.disabled(history.entries.isEmpty)
                }
                if filteredHistory.isEmpty {
                    Text(history.entries.isEmpty ? "No dictations recorded yet." : "No matching entries.").foregroundStyle(.secondary)
                } else {
                    ForEach(filteredHistory) { historyEntryRow($0) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func historyEntryRow(_ entry: DictationHistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.text).lineLimit(3)
            HStack(spacing: 8) {
                Text(entry.timestamp.formatted(date: .abbreviated, time: .shortened))
                Text(entry.localeIdentifier)
                if let app = entry.destinationApp, !app.isEmpty { Text(app) }
                Text(entry.outcomeLabel)
                Spacer()
                Button("Copy") { onCopyHistory(entry.text) }
                Button("Delete", role: .destructive) { history.remove(id: entry.id) }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private var permissionsSection: some View {
        Form {
            if permissions.secureInputActive {
                Section {
                    GroupBox {
                        Label("Secure Input is active in another app. Global shortcuts and automatic paste are paused until that field loses focus.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            Section("System Permissions") {
                permissionRow("Microphone", state: micState) {
                    if permissions.microphone == .notDetermined {
                        Button("Request") { Task { _ = await permissions.requestMicrophoneAccess() } }
                    } else { Button("Open Settings") { openSettings(permissions.openMicrophoneSettings()) } }
                }
                permissionRow("Accessibility", state: (permissions.accessibilityGranted ? "Granted" : "Not Granted", permissions.accessibilityGranted ? .green : .orange)) {
                    if !permissions.accessibilityGranted { Button("Request") { permissions.promptAccessibilityAccess() } }
                    Button("Open Settings") { openSettings(permissions.openAccessibilitySettings()) }
                }
                permissionRow("Clipboard Restore", state: clipboardState) {
                    if permissions.clipboardRestore == .askOrDefault { Button("Request Access") { permissions.requestClipboardRestoreAccess() } }
                    Button("Open Settings") { openSettings(permissions.openPrivacySettings()) }
                }
                if let permissionsError { Text(permissionsError).font(.caption).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
    }

    private func permissionRow<A: View>(_ title: String, state: (text: String, color: Color), @ViewBuilder actions: () -> A) -> some View {
        LabeledContent(title) { HStack(spacing: 8) { statusPill(state.text, color: state.color); actions() } }
    }

    private func statusPill(_ text: String, color: Color) -> some View {
        Text(text).font(.caption.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.14)))
    }

    private var filteredHistory: [DictationHistoryEntry] {
        let query = historySearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return history.entries }
        return history.entries.filter {
            $0.text.localizedCaseInsensitiveContains(query) || ($0.destinationApp ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    private var micState: (text: String, color: Color) {
        switch permissions.microphone {
        case .notDetermined: ("Not Determined", .secondary)
        case .granted: ("Granted", .green)
        case .denied: ("Denied", .red)
        case .restricted: ("Restricted", .red)
        }
    }

    private var clipboardState: (text: String, color: Color) {
        switch permissions.clipboardRestore {
        case .alwaysAllow: ("Always Allow", .green)
        case .askOrDefault: ("Ask or Default", .orange)
        case .denied: ("Denied", .red)
        }
    }

    private func openSettings(_ opened: Bool) { permissionsError = opened ? nil : "Could not open System Settings." }

    private func refreshLocales() {
        localeTask?.cancel()
        let token = UUID()
        localeLoadToken = token
        localeTask = Task { await loadLocales(token: token) }
    }

    private func startLocaleRelease(for info: SpeechLocaleInfo) {
        localeTask?.cancel()
        let token = UUID()
        localeLoadToken = token
        localeTask = Task {
            guard !Task.isCancelled, localeLoadToken == token else { return }
            await SpeechAssets.releaseReservation(for: info.locale)
            guard !Task.isCancelled, localeLoadToken == token else { return }
            await loadLocales(token: token)
        }
    }

    private func loadLocales(token: UUID) async {
        let requestedLocale = settings.localeIdentifier
        async let fetched = SpeechAssets.availableLocales()
        async let canonical = SpeechAssets.canonicalLocale(for: requestedLocale)
        let (list, resolved) = await (fetched, canonical)
        guard !Task.isCancelled, localeLoadToken == token else { return }
        locales = list
        if settings.localeIdentifier == requestedLocale {
            activeCanonicalLocaleID = resolved?.identifier
        }
    }

    private func startLocaleDownload(for info: SpeechLocaleInfo) {
        cancelLocaleDownload()
        let token = UUID()
        downloadToken = token
        localeError = nil
        downloadingLocaleID = info.id
        downloadProgress = 0
        downloadTask = Task {
            defer {
                if downloadToken == token {
                    downloadingLocaleID = nil; downloadTask = nil; downloadToken = nil
                }
            }
            do {
                _ = try await SpeechAssets.ensureInstalled(locale: info.locale) { progress in
                    guard downloadToken == token else { return }
                    downloadProgress = progress
                }
                guard !Task.isCancelled, downloadToken == token else { return }
                refreshLocales()
            } catch is CancellationError {
            } catch {
                guard downloadToken == token else { return }
                localeError = error.localizedDescription
            }
        }
    }

    private func cancelLocaleDownload() {
        downloadTask?.cancel(); downloadTask = nil; downloadToken = nil; downloadingLocaleID = nil; downloadProgress = 0
    }

    private func cancelLocaleTasks() {
        localeTask?.cancel(); localeTask = nil; localeLoadToken = UUID(); cancelLocaleDownload()
    }
}
