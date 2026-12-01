import Foundation

/// OCR and translation share the installed pairs for the current target and quality.
actor InstalledLanguagePreferences {
    typealias Loader = @Sendable (String, TranslationQuality) async throws -> [String]

    private struct Snapshot {
        let target: String
        let quality: TranslationQuality
        let languages: [String]
        let loadedAt: ContinuousClock.Instant
    }

    private let load: Loader
    private let cacheLifetime: Duration
    private var snapshot: Snapshot?
    private var revision = 0

    init(cacheLifetime: Duration = .seconds(30), load: @escaping Loader = { target, quality in
        try await TranslationEngine.installedRecognitionLanguages(target: target, quality: quality)
    }) {
        self.cacheLifetime = cacheLifetime
        self.load = load
    }

    func invalidate() {
        revision += 1
        snapshot = nil
    }

    func languages(target: String, quality: TranslationQuality) async throws -> [String] {
        try Task.checkCancellation()
        if let snapshot, snapshot.target == target, snapshot.quality == quality,
           snapshot.loadedAt.duration(to: .now) < cacheLifetime {
            return snapshot.languages
        }
        let startedAtRevision = revision
        let languages = try await load(target, quality)
        try Task.checkCancellation()
        if startedAtRevision == revision {
            snapshot = Snapshot(target: target, quality: quality, languages: languages, loadedAt: .now)
        }
        return languages
    }
}
