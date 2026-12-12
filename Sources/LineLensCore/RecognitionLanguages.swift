import Foundation

package enum RecognitionLanguages {
    package static let customSelection = "custom"

    package struct Option: Identifiable, Equatable {
        package let id: String
        package let ocrLanguage: String

        package init(id: String, ocrLanguage: String) {
            self.id = id
            self.ocrLanguage = ocrLanguage
        }
    }

    /// Keep Vision's explicit region or script in saved OCR IDs (ja-JP, zh-Hant).
    /// Locale.Language.script also returns inferred scripts such as Jpan for ja-JP.
    package static func ocrIdentifier(_ language: Locale.Language) -> String {
        let withoutScript = Locale.Language(languageCode: language.languageCode, region: language.region)
        let script = language == withoutScript ? nil : language.script?.identifier
        return [language.languageCode?.identifier, script, language.region?.identifier]
            .compactMap { $0 }.joined(separator: "-")
    }

    /// Vision uses regional identifiers (en-US, ko-KR), while Translation often
    /// uses a language alone (en, ko). Match scripts too so Chinese variants stay distinct.
    package static func options(ocrLanguages: [String], translationLanguages: [String]) -> [Option] {
        let ocr = Array(Set(ocrLanguages)).sorted()
        return Set(translationLanguages).sorted().compactMap { identifier in
            let language = Locale.Language(identifier: identifier)
            let candidates = ocr.filter {
                let candidate = Locale.Language(identifier: $0)
                return candidate.languageCode == language.languageCode && candidate.script == language.script
            }
            let matching = candidates.first { Locale.Language(identifier: $0).maximalIdentifier == language.maximalIdentifier }
                ?? candidates.first
            return matching.map { Option(id: identifier, ocrLanguage: $0) }
        }
    }

    package static func selection(ocrLanguage: String, sourceLanguage: String, options: [Option]) -> String {
        if ocrLanguage == "auto", sourceLanguage == "auto" { return "auto" }
        let source = Locale.Language(identifier: sourceLanguage).minimalIdentifier
        return options.first {
            $0.ocrLanguage == ocrLanguage && Locale.Language(identifier: $0.id).minimalIdentifier == source
        }?.id ?? customSelection
    }

    package static func ocrPriority(downloadedLanguages: [String], supportedLanguages: [String]) -> [String] {
        let preferred = options(ocrLanguages: supportedLanguages, translationLanguages: downloadedLanguages)
            .map(\.ocrLanguage)
        guard !preferred.isEmpty else { return [] }
        // Preserve other Vision languages as lower-priority candidates. Installed
        // Translation models are a preference, not an OCR language restriction.
        var seen = Set<String>()
        return (preferred + supportedLanguages).filter { seen.insert($0).inserted }
    }
}
