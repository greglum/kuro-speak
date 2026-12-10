import Foundation
import Speech

struct SpeechLocaleInfo: Sendable, Equatable, Identifiable {
    let id: String
    let locale: Locale
    let displayName: String
    let isInstalled: Bool
}

enum SpeechAssetState: Sendable, Equatable {
    case unsupported, notInstalled, downloading(Double), installed
}

enum SpeechAssets {
    /// Installs in flight per locale. A cancelled caller must not release a reservation another caller still needs.
    @MainActor private static var installs: [String: (count: Int, release: Bool)] = [:]
    @MainActor private static var lastChange: Task<Void, Never>?

    /// Runs reservation changes one at a time, so a release never interleaves with another caller's reserve.
    @MainActor private static func serialized<T: Sendable>(
        cancellable: Bool = false, _ change: @escaping @MainActor @Sendable () async throws -> T) async throws -> T {
        let previous = lastChange
        let task = Task { @MainActor in
            await previous?.value
            return try await change()
        }
        lastChange = Task { _ = try? await task.value }
        // A caller cancelled while queued must not go on to evict or reserve. Cleanup always runs to the end.
        guard cancellable else { return try await task.value }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    @MainActor private static func endInstall(_ id: String, succeeded: Bool) -> Bool {
        guard var entry = installs[id] else { return false }
        entry.count -= 1
        if succeeded { entry.release = false }
        installs[id] = entry.count > 0 ? entry : nil
        return entry.count == 0 && entry.release
    }

    static func canonicalLocale(for identifier: String) async -> Locale? {
        await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier))
    }

    static func availableLocales() async -> [SpeechLocaleInfo] {
        async let supported = SpeechTranscriber.supportedLocales
        async let installed = SpeechTranscriber.installedLocales
        let (supportedLocales, installedLocales) = await (supported, installed)
        let installedIDs = Set(installedLocales.map(\.identifier))
        let displayLocale = Locale.current
        var locales: [String: SpeechLocaleInfo] = [:]
        for locale in supportedLocales + installedLocales {
            let id = locale.identifier
            locales[id] = SpeechLocaleInfo(
                id: id,
                locale: locale,
                displayName: displayLocale.localizedString(forIdentifier: id) ?? id,
                isInstalled: installedIDs.contains(id)
            )
        }
        return locales.values.sorted { lhs, rhs in
            if lhs.isInstalled != rhs.isInstalled { return lhs.isInstalled }
            let order = lhs.displayName.compare(rhs.displayName, locale: displayLocale)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }

    static func status(for locale: Locale) async -> SpeechAssetState {
        guard let resolved = await canonicalLocale(for: locale.identifier) else { return .unsupported }
        switch await AssetInventory.status(forModules: [transcriber(locale: resolved)]) {
        case .unsupported: return .unsupported
        case .supported: return .notInstalled
        case .downloading: return .downloading(0)
        case .installed: return .installed
        @unknown default: return .unsupported
        }
    }

    static func ensureInstalled(
        locale: Locale, keeping activeIdentifier: String? = nil,
        onProgress: (@MainActor @Sendable (Double) -> Void)? = nil
    ) async throws -> Locale {
        guard let resolved = await canonicalLocale(for: locale.identifier) else {
            throw DictationError.modelUnavailable
        }
        try Task.checkCancellation()
        let id = resolved.identifier
        try await serialized(cancellable: true) {
            try Task.checkCancellation()
            let reserved = await AssetInventory.reservedLocales
            if !reserved.contains(resolved), reserved.count >= AssetInventory.maximumReservedLocales {
                // Never evict the language in use or one that is still installing.
                let active = await canonicalLocale(for: activeIdentifier ?? id)
                if let oldest = reserved.first(where: { $0 != resolved && $0 != active && installs[$0.identifier] == nil }) {
                    await AssetInventory.release(reservedLocale: oldest)
                }
            }
            let newlyReserved = try await AssetInventory.reserve(locale: resolved)
            installs[id, default: (count: 0, release: false)].count += 1
            if newlyReserved { installs[id]?.release = true }
        }
        do {
            try Task.checkCancellation()
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber(locale: resolved)]) {
                let downloadProgress = request.progress
                try await withThrowingTaskGroup(of: Void.self) { group in
                    if let onProgress {
                        group.addTask {
                            var lastFraction: Double?
                            while !Task.isCancelled {
                                let fraction = downloadProgress.fractionCompleted
                                if fraction != lastFraction, fraction < 1 {
                                    await onProgress(fraction)
                                    lastFraction = fraction
                                }
                                try await Task.sleep(for: .milliseconds(100))
                            }
                        }
                    }
                    defer { group.cancelAll() }
                    try await withTaskCancellationHandler {
                        try await request.downloadAndInstall()
                    } onCancel: {
                        downloadProgress.cancel()
                    }
                }
            }
            try Task.checkCancellation()
            await onProgress?(1)
            try Task.checkCancellation()
            _ = await endInstall(id, succeeded: true)
            return resolved
        } catch {
            try? await serialized {
                if endInstall(id, succeeded: false) { await AssetInventory.release(reservedLocale: resolved) }
            }
            throw error
        }
    }

    static func releaseReservation(for locale: Locale) async {
        guard let resolved = await canonicalLocale(for: locale.identifier) else { return }
        try? await serialized {
            if installs[resolved.identifier] == nil { await AssetInventory.release(reservedLocale: resolved) }
        }
    }

    static func transcriber(locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: []
        )
    }
}
