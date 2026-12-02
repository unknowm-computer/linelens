import Foundation
import LineLensCore
import NaturalLanguage
import Observation
// TranslationSession lacks Sendable annotations in the macOS 15 API. Each session is
// used sequentially within its translationTask and is never stored or shared between tasks.
@preconcurrency import Translation

@MainActor @Observable
final class TranslationEngine {
    struct LanguageChoices: Sendable {
        var sources: [String] = []
        var targets: [String] = []
        var installed: [String] = []
    }

    struct LanguagePair: Hashable {
        let source: String
        let target: String
        let quality: TranslationQuality
    }

    private struct Job {
        var id = UUID()
        var allowsDownload = false
        let blocks: [TextBlock]
        let languages: LanguagePair
    }

    var configuration: TranslationSession.Configuration?
    var isWorking = false
    var message: String? {
        if isPreparingDownload { return "시스템 다운로드 안내를 확인해 주세요." }
        let note = downloadOffer.flatMap { downloadNotes[$0] } ?? job.flatMap { downloadNotes[$0.languages] }
        let messages = issues + [note].compactMap { $0 }
        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }
    var downloadOffers: [LanguagePair] { awaitingDownload.map(\.languages) }
    var downloadOffer: LanguagePair? { awaitingDownload.first?.languages }
    private(set) var unavailableBlockIDs: Set<UUID> = []
    var supportedLanguages: [String] = []
    var needsPresentation: (() -> Void)?
    var didFinish: (() -> Void)?
    private var job: Job?
    private var queued: [Job] = []
    private var awaitingDownload: [Job] = []
    private var downloadNotes: [LanguagePair: String] = [:]
    private var issues: [String] = []
    private var isPreparingDownload = false
    private var runningJobID: UUID?
    private var results: [UUID: String] = [:]
    private var completion: (([UUID: String]) -> Void)?
    private var lastConfiguration: TranslationSession.Configuration?
    private let cache = LRUCache<String, String>(capacity: 500)
    private let languageRouting = TranslationLanguageRouting()
    let languagePreferences: InstalledLanguagePreferences
    private var languagePreferenceTask: Task<Void, Never>?
    private var languageLoadID = UUID()

    init(languagePreferences: InstalledLanguagePreferences = InstalledLanguagePreferences()) {
        self.languagePreferences = languagePreferences
    }

    func loadLanguages(quality: TranslationQuality = .speed) async {
        let token = UUID()
        languageLoadID = token
        let languages = await Self.availableLanguages(quality: quality)
        if token == languageLoadID { supportedLanguages = languages }
    }

    private nonisolated static func availableLanguages(quality: TranslationQuality) async -> [String] {
        let availability = makeAvailability(quality: quality)
        let languages = await availability.supportedLanguages
        return languages.map(\.minimalIdentifier).sorted()
    }

    nonisolated static func installedRecognitionLanguages(target: String, quality: TranslationQuality) async throws -> [String] {
        let availability = makeAvailability(quality: quality)
        let targetLanguage = Locale.Language(identifier: target)
        var installed: [String] = []
        for language in await availability.supportedLanguages {
            try Task.checkCancellation()
            if await availability.status(from: language, to: targetLanguage) == .installed {
                installed.append(language.minimalIdentifier)
            }
        }
        // Same-language translation is unsupported. An installed pairing also
        // establishes that its target assets are present; keep target text legible.
        if !installed.isEmpty { installed.append(targetLanguage.minimalIdentifier) }
        return Array(Set(installed)).sorted()
    }

    nonisolated static func downloadedLanguageChoices(
        source: String, target: String, languages: [String], quality: TranslationQuality,
        includeInstalledLanguages: Bool = false
    ) async -> LanguageChoices {
        let availability = makeAvailability(quality: quality)
        return await downloadedLanguageChoices(source: source, target: target, languages: languages,
            includeInstalledLanguages: includeInstalledLanguages) { source, target in
                await availability.status(from: source, to: target) == .installed
            }
    }

    nonisolated static func downloadedLanguageChoices(
        source: String, target: String, languages: [String], includeInstalledLanguages: Bool,
        isInstalled: (Locale.Language, Locale.Language) async -> Bool
    ) async -> LanguageChoices {
        struct Pair: Hashable {
            let source: Locale.Language
            let target: Locale.Language
        }
        let candidates = languages.map { Locale.Language(identifier: $0) }
        let selectedTarget = Locale.Language(identifier: target)
        let possibleSources = source == "auto" ? candidates : [Locale.Language(identifier: source)]
        var choices = LanguageChoices()
        var checkedPairs: [Pair: Bool] = [:]
        var installedLanguages = Set<Locale.Language>()

        func checkPair(from source: Locale.Language, to target: Locale.Language) async -> Bool {
            guard !Task.isCancelled, source != target else { return false }
            let pair = Pair(source: source, target: target)
            if let checked = checkedPairs[pair] { return checked }
            let installed = await isInstalled(source, target)
            checkedPairs[pair] = installed
            if installed {
                installedLanguages.insert(source)
                installedLanguages.insert(target)
            }
            return installed
        }
        for (identifier, candidate) in zip(languages, candidates) {
            guard !Task.isCancelled else { return LanguageChoices() }
            if await checkPair(from: candidate, to: selectedTarget) {
                choices.sources.append(identifier)
            }
        }
        // With no sample for automatic detection, a target is selectable if it
        // already has at least one installed source pairing.
        for (identifier, candidate) in zip(languages, candidates) {
            for possibleSource in possibleSources {
                guard !Task.isCancelled else { return LanguageChoices() }
                if await checkPair(from: possibleSource, to: candidate) {
                    choices.targets.append(identifier)
                    break
                }
            }
        }
        if includeInstalledLanguages {
            // OCR can use either end of an installed pair, regardless of the
            // current translation source and target. Reuse the checks above.
            for candidate in candidates where !installedLanguages.contains(candidate) {
                for other in candidates {
                    guard !Task.isCancelled else { return LanguageChoices() }
                    if await checkPair(from: candidate, to: other) { break }
                    if await checkPair(from: other, to: candidate) { break }
                }
            }
            choices.installed = languages.filter { installedLanguages.contains(Locale.Language(identifier: $0)) }
        }
        return choices
    }

    func cancel() {
        languagePreferenceTask?.cancel()
        languagePreferenceTask = nil
        job = nil
        queued = []
        awaitingDownload = []
        downloadNotes = [:]
        issues = []
        runningJobID = nil
        isPreparingDownload = false
        unavailableBlockIDs = []
        results = [:]
        completion = nil
        configuration = nil
        isWorking = false
    }

    func clearRecognitionCaches() {
        cache.removeAll()
        languageRouting.clearCache()
        Task { [languagePreferences] in await languagePreferences.invalidate() }
    }

    func requestLanguageDownload(_ languages: LanguagePair? = nil) {
        guard !isWorking, let pair = languages ?? downloadOffer,
              let index = awaitingDownload.firstIndex(where: { $0.languages == pair }) else { return }
        var pending = awaitingDownload.remove(at: index)
        pending.id = UUID()
        pending.allowsDownload = true
        start(pending)
    }

    func submit(blocks: [TextBlock], settings: AppSettings, sourceContext: String? = nil, screenBlocks: [TextBlock]? = nil,
                preferredLanguages: [String]? = nil,
                completion: @escaping ([UUID: String]) -> Void) {
        let priorNotes = downloadNotes
        cancel()
        guard !blocks.isEmpty else { return }

        func enqueue(using preferred: [String]) {
            enqueueBlocks(blocks, settings: settings, sourceContext: sourceContext, screenBlocks: screenBlocks,
                          preferredLanguages: preferred, priorNotes: priorNotes, completion: completion)
        }
        if settings.sourceLanguage != "auto" || preferredLanguages != nil {
            enqueue(using: preferredLanguages ?? [])
            return
        }
        isWorking = true
        languagePreferenceTask = Task {
            let preferred = (try? await languagePreferences.languages(target: settings.targetLanguage, quality: settings.translationQuality)) ?? []
            guard !Task.isCancelled else { return }
            languagePreferenceTask = nil
            enqueue(using: preferred)
        }
    }

    private func enqueueBlocks(_ blocks: [TextBlock], settings: AppSettings, sourceContext: String?, screenBlocks: [TextBlock]?,
                               preferredLanguages: [String], priorNotes: [LanguagePair: String],
                               completion: @escaping ([UUID: String]) -> Void) {
        let sources = languageRouting.sources(for: blocks, requested: settings.sourceLanguage, target: settings.targetLanguage,
                                             context: sourceContext, screenBlocks: screenBlocks, preferredLanguages: preferredLanguages)
        var sourceOrder: [String] = []
        var groups: [String: [TextBlock]] = [:]
        for (block, source) in zip(blocks, sources) {
            guard let source else { results[block.id] = block.source; continue }
            let pair = LanguagePair(source: source, target: settings.targetLanguage, quality: settings.translationQuality)
            if let value = cache.value(forKey: cacheKey(block.source, languages: pair)) {
                results[block.id] = value
            } else {
                if groups[source] == nil { sourceOrder.append(source) }
                groups[source, default: []].append(block)
            }
        }

        queued = sourceOrder.compactMap { source in
            guard let group = groups[source] else { return nil }
            let pair = LanguagePair(source: source, target: settings.targetLanguage, quality: settings.translationQuality)
            downloadNotes[pair] = priorNotes[pair]
            return Job(blocks: group, languages: pair)
        }
        guard !queued.isEmpty else {
            let completed = results
            results = [:]
            let finishedLookup = isWorking
            isWorking = false
            completion(completed)
            if finishedLookup { didFinish?() }
            return
        }
        self.completion = completion
        start(queued.removeFirst())
        if !results.isEmpty { completion(results) }
    }

    private func start(_ next: Job) {
        job = next
        isWorking = true
        var config = Self.makeConfiguration(source: next.languages.source, target: next.languages.target, quality: next.languages.quality)
        if let old = lastConfiguration, old.source == config.source, old.target == config.target {
            let sameStrategy: Bool
            if #available(macOS 26.4, *) { sameStrategy = old.preferredStrategy == config.preferredStrategy }
            else { sameStrategy = true }
            if sameStrategy { config = old; config.invalidate() }
        }
        lastConfiguration = config
        configuration = config
    }

    func run(using session: TranslationSession) async {
        await run(checkAvailability: Self.languageStatus, prepare: { try await session.prepareTranslation() }) { requests, publish in
            for try await response in session.translate(batch: requests) {
                try Task.checkCancellation()
                publish(response.clientIdentifier, response.sourceText, response.targetText)
            }
        }
    }

    func run(
        checkAvailability: (LanguagePair) async -> LanguageAvailability.Status,
        prepare: () async throws -> Void,
        translate: @MainActor ([TranslationSession.Request], @MainActor (String?, String, String) -> Void) async throws -> Void
    ) async {
        guard let current = job, runningJobID != current.id, !Task.isCancelled else { return }
        runningJobID = current.id
        defer { finish(current) }
        let pair = current.languages
        var requestedDownload = false
        do {
            guard pair.source != "auto" else {
                recordIssue("원문 언어를 감지하지 못했습니다. 결과 창에서 인식 언어를 선택해 주세요.", for: current)
                return
            }
            let status = await checkAvailability(pair)
            guard isCurrent(current) else { return }
            switch status {
            case .unsupported: throw LineLensError.unsupportedTranslation
            case .supported:
                guard current.allowsDownload else {
                    let isNew = downloadNotes[pair] == nil
                    deferDownload(current, note: downloadNotes[pair] ?? "이 언어 조합을 번역하려면 모델 다운로드가 필요합니다.")
                    if isNew { needsPresentation?() }
                    return
                }
                requestedDownload = true
                isPreparingDownload = true
                try await prepare()
                await languagePreferences.invalidate()
                try Task.checkCancellation()
            case .installed: break
            @unknown default: throw LineLensError.unsupportedTranslation
            }
            guard isCurrent(current) else { return }
            isPreparingDownload = false
            downloadNotes.removeValue(forKey: pair)
            let requests = current.blocks.filter { results[$0.id] == nil }.map {
                TranslationSession.Request(sourceText: $0.source, clientIdentifier: $0.id.uuidString)
            }
            var lastPublished = Date.distantPast
            try await translate(requests) { identifier, source, translation in
                guard self.isCurrent(current), let identifier, let id = UUID(uuidString: identifier) else { return }
                self.results[id] = translation
                self.unavailableBlockIDs.remove(id)
                self.cache.insert(translation, forKey: self.cacheKey(source, languages: pair))
                if Date.now.timeIntervalSince(lastPublished) >= 0.1 {
                    lastPublished = .now
                    self.completion?(self.results)
                }
            }
            guard isCurrent(current) else { return }
            if current.blocks.contains(where: { results[$0.id] == nil }) {
                recordIssue("일부 문단의 번역 결과를 받지 못했습니다.", for: current)
            }
            completion?(results)
        } catch {
            guard job?.id == current.id else { return }
            if requestedDownload && isPreparingDownload {
                let cancelled = Task.isCancelled || error is CancellationError || (error as? CocoaError)?.code == .userCancelled
                deferDownload(current, note: cancelled ? "시스템 다운로드 창을 닫았습니다."
                              : "번역 모델을 준비하지 못했습니다. \(error.localizedDescription)")
            } else if !Task.isCancelled {
                recordIssue("\(pair.source) → \(pair.target) 번역 실패. \(error.localizedDescription)", for: current)
            }
            if !results.isEmpty { completion?(results) }
        }
    }

    private func deferDownload(_ current: Job, note: String) {
        downloadNotes[current.languages] = note
        if current.allowsDownload {
            // Keep the outcome of the user's chosen download visible when other
            // language pairs also still need models.
            awaitingDownload.insert(current, at: 0)
        } else {
            awaitingDownload.append(current)
        }
        markUnavailable(current)
    }

    private func recordIssue(_ note: String, for current: Job) {
        downloadNotes.removeValue(forKey: current.languages)
        issues.append(note)
        markUnavailable(current)
        needsPresentation?()
    }

    private func markUnavailable(_ current: Job) {
        for block in current.blocks where results[block.id] == nil { unavailableBlockIDs.insert(block.id) }
    }

    private func finish(_ current: Job) {
        guard job?.id == current.id else { return }
        runningJobID = nil
        isPreparingDownload = false
        if !queued.isEmpty {
            start(queued.removeFirst())
            return
        }
        job = nil
        configuration = nil
        isWorking = false
        if awaitingDownload.isEmpty {
            completion = nil
            results = [:]
        }
        didFinish?()
    }

    private nonisolated static func languageStatus(_ pair: LanguagePair) async -> LanguageAvailability.Status {
        await makeAvailability(quality: pair.quality).status(from: Locale.Language(identifier: pair.source),
                                                           to: Locale.Language(identifier: pair.target))
    }

    static var supportsQualitySelection: Bool {
        if #available(macOS 26.4, *) { return true }
        return false
    }

    static func makeConfiguration(source: String, target: String, quality: TranslationQuality) -> TranslationSession.Configuration {
        let sourceLanguage = source == "auto" ? nil : Locale.Language(identifier: source)
        let targetLanguage = Locale.Language(identifier: target)
        if #available(macOS 26.4, *) {
            return TranslationSession.Configuration(source: sourceLanguage, target: targetLanguage,
                preferredStrategy: quality == .speed ? .lowLatency : .highFidelity)
        }
        return TranslationSession.Configuration(source: sourceLanguage, target: targetLanguage)
    }

    private nonisolated static func makeAvailability(quality: TranslationQuality) -> LanguageAvailability {
        if #available(macOS 26.4, *) {
            return LanguageAvailability(preferredStrategy: quality == .speed ? .lowLatency : .highFidelity)
        }
        return LanguageAvailability()
    }

    static func resolvedSourceLanguage(_ language: String, context: String) -> String {
        guard language == "auto" else { return language }
        return NLLanguageRecognizer.dominantLanguage(for: context)?.rawValue ?? "auto"
    }

    private func isCurrent(_ value: Job) -> Bool { job?.id == value.id && !Task.isCancelled }
    private func cacheKey(_ text: String, languages: LanguagePair) -> String {
        "\(languages.quality.rawValue)|\(languages.source)|\(languages.target)|\(text)"
    }
}
