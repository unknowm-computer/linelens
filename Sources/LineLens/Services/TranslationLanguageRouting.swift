import Foundation
import LineLensCore
import NaturalLanguage

final class TranslationLanguageRouting {
    private struct Sample {
        let hasLetters: Bool
        let language: String?
        let script: String?
        let confident: Bool

        init(_ text: String, preferredModels: Set<String>) {
            let letters = text.unicodeScalars.lazy.filter { CharacterSet.letters.contains($0) }.count
            hasLetters = letters > 0
            let ranked: [(key: NLLanguage, value: Double)]
            if hasLetters {
                let recognizer = NLLanguageRecognizer()
                recognizer.processString(text)
                ranked = recognizer.languageHypotheses(withMaximum: preferredModels.isEmpty ? 2 : 5)
                    .sorted { $0.value > $1.value }
            } else { ranked = [] }
            guard let best = ranked.first else { language = nil; script = nil; confident = false; return }
            let inferred = best.key.rawValue
            let inferredScript = TranslationLanguageRouting.writingSystem(inferred)
            let words = text.split(whereSeparator: { !$0.isLetter })
            let hasSeveralWords = words.lazy.filter { $0.contains(where: \.isLowercase) }.prefix(2).count == 2
            let kana = text.contains(#/[\p{sc=Hira}\p{sc=Kana}]/#)
            let hangul = text.contains(#/\p{sc=Hang}/#)
            // A Latin brand prefix can outweigh the Japanese/Korean word attached to it.
            if kana != hangul, !hasSeveralWords {
                language = kana ? "ja" : "ko"
                script = kana ? "Han" : "Kore"
                confident = true
                return
            }
            let margin = best.value - (ranked.dropFirst().first?.value ?? 0)
            // A clear foreign sentence still identifies its own language even
            // when that model is missing. Short uncertain labels need context.
            let strongEvidence = best.value >= 0.85 || (words.count >= 4 && best.value >= 0.7 && margin >= 0.4)
            let uncertainUninstalled = !preferredModels.isEmpty && !strongEvidence
                && !preferredModels.contains(TranslationLanguageRouting.modelIdentifier(inferred))
            if uncertainUninstalled {
                // Among plausible alternatives, favor an installed model of
                // the same script. An unrelated installed language is no evidence.
                let alternative = ranked.dropFirst().first {
                    $0.value * 3 >= best.value
                        && TranslationLanguageRouting.writingSystem($0.key.rawValue) == inferredScript
                        && preferredModels.contains(TranslationLanguageRouting.modelIdentifier($0.key.rawValue))
                }
                language = alternative?.key.rawValue ?? inferred
            } else {
                language = inferred
            }
            let hanCount = text.unicodeScalars.lazy.filter { $0.properties.isIdeographic }.count
            if hanCount > 0, hanCount < 12, !kana, !hangul, !hasSeveralWords {
                // Short shared Han names and section labels need their surrounding text.
                script = "Han"
                confident = false
                return
            }
            script = inferredScript
            if uncertainUninstalled || (inferredScript == "Latn" && !hasSeveralWords) {
                // Neither ambiguous model choices nor isolated brands should
                // determine the language of the neighboring rows.
                confident = false
                return
            }
            // Short Latin UI labels often get several similarly plausible guesses.
            // Kana and Hangul can identify even a short label with high confidence.
            confident = (best.value >= 0.85 && letters >= 2)
                || (letters >= 5 && best.value >= 0.6 && margin >= 0.2)
                || (letters >= 10 && best.value >= 0.4 && margin >= 0.2)
        }
    }

    // One large accessibility snapshot can contain up to 1,500 nodes. Reuse guesses
    // for unchanged labels when only a handful of blocks need translating again.
    private let guesses = LRUCache<String, Sample>(capacity: 1500)
    private var preferredModels: Set<String> = []

    func clearCache() {
        guesses.removeAll()
        preferredModels.removeAll()
    }

    private func sample(_ block: TextBlock) -> Sample {
        if let existing = guesses.value(forKey: block.source) { return existing }
        let guess = Sample(block.source, preferredModels: preferredModels)
        guesses.insert(guess, forKey: block.source)
        return guess
    }

    /// A nil source preserves a target-language or non-linguistic block verbatim.
    func sources(for blocks: [TextBlock], requested: String, target: String, context: String?,
                 screenBlocks: [TextBlock]?, preferredLanguages: [String] = []) -> [String?] {
        let models = requested == "auto" ? Set(preferredLanguages.map(Self.modelIdentifier)) : []
        if preferredModels != models {
            guesses.removeAll()
            preferredModels = models
        }
        let targetCode = Locale.Language(identifier: target).languageCode
        func isTarget(_ id: String?) -> Bool {
            guard let id else { return false }
            return Locale.Language(identifier: id).languageCode == targetCode
        }
        if requested != "auto" {
            return blocks.map {
                let guess = sample($0)
                return !guess.hasLetters || isTarget(guess.language) || isTarget(requested) ? nil : requested
            }
        }

        var screen = screenBlocks ?? blocks
        let indices: [Int]
        if screenBlocks == nil {
            indices = Array(blocks.indices)
        } else {
            var byID: [UUID: Int] = [:]
            for (index, block) in screen.enumerated() { byID[block.id] = index }
            indices = blocks.map { block in
                if let index = byID[block.id] {
                    if screen[index].source != block.source { screen[index] = block }
                    return index
                }
                let index = screen.count
                byID[block.id] = index
                screen.append(block)
                return index
            }
        }

        let samples = screen.map(sample)
        var neighbors = [Int?](repeating: nil, count: samples.count)
        func findAnchors(_ indices: some Sequence<Int>) {
            var latest: [String: Int] = [:]
            for index in indices {
                guard let script = samples[index].script else { continue }
                if samples[index].confident {
                    latest[script] = index
                } else if let anchor = latest[script] {
                    if let prior = neighbors[index], abs(index - prior) <= abs(index - anchor) { continue }
                    neighbors[index] = anchor
                }
            }
        }
        findAnchors(samples.indices)
        findAnchors(samples.indices.reversed())
        lazy var fallback: String? = {
            let text = context ?? screen.map(\.source).joined(separator: "\n")
            if models.isEmpty { return NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue }
            if screen.count == 1, text == screen[0].source { return samples[0].language }
            return Sample(text, preferredModels: models).language
        }()
        return indices.map { index in
            let sample = samples[index]
            guard sample.hasLetters else { return nil }
            if sample.confident, let id = sample.language { return isTarget(id) ? nil : id }

            // For a short label such as "Page 124" use the nearest reliable
            // paragraph with a compatible script, then the full-screen context.
            if let neighbor = neighbors[index], abs(neighbor - index) <= 4, let nearby = samples[neighbor].language {
                return isTarget(nearby) ? nil : nearby
            }
            let source: String?
            if let fallback, !isTarget(fallback) || sample.script == nil || Self.writingSystem(fallback) == sample.script {
                source = fallback
            } else {
                source = sample.language ?? fallback
            }
            return isTarget(source) ? nil : (source ?? "auto")
        }
    }

    // Translation may report a regional identifier (en-US, zh-TW) while
    // NaturalLanguage reports the language or script (en, zh-Hant).
    private static func modelIdentifier(_ id: String) -> String {
        let language = Locale.Language(identifier: id)
        return Locale.Language(languageCode: language.languageCode, script: language.script).minimalIdentifier
    }

    private static func writingSystem(_ id: String?) -> String? {
        guard let id, let script = Locale.Language(identifier: id).script?.identifier else { return nil }
        // Pure Han labels such as 設定 provide little evidence for Japanese vs Chinese.
        return ["Jpan", "Hans", "Hant"].contains(script) ? "Han" : script
    }
}
