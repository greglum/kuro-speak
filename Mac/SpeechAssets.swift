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
        locale: Locale,
        onProgress: (@MainActor @Sendable (Double) -> Void)? = nil
    ) async throws -> Locale {
        guard let resolved = await canonicalLocale(for: locale.identifier) else {
            throw DictationError.modelUnavailable
        }
        try Task.checkCancellation()
        let reserved = await AssetInventory.reservedLocales
        if !reserved.contains(resolved), reserved.count >= AssetInventory.maximumReservedLocales,
           let oldest = reserved.first(where: { $0 != resolved }) {
            await AssetInventory.release(reservedLocale: oldest)
        }
        let newlyReserved = try await AssetInventory.reserve(locale: resolved)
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
            return resolved
        } catch {
            if newlyReserved {
                await AssetInventory.release(reservedLocale: resolved)
            }
            throw error
        }
    }

    static func releaseReservation(for locale: Locale) async {
        guard let resolved = await canonicalLocale(for: locale.identifier) else { return }
        await AssetInventory.release(reservedLocale: resolved)
    }

    static func transcriber(
        locale: Locale,
        attributeOptions: Set<SpeechTranscriber.ResultAttributeOption> = []
    ) -> SpeechTranscriber {
        SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: attributeOptions
        )
    }
}
