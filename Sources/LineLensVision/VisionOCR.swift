import CoreGraphics
import Foundation
import LineLensCore
import Vision

package enum VisionOCR {
    package struct UnsupportedLanguage: Error {}

    package static func recognize(_ image: CGImage, request: OCRWorkerRequest) async throws -> ([TextLine], OCRMode) {
        let initial = try recognitionRequest(language: request.language, mode: request.mode,
                                             preferredLanguages: request.preferredLanguages)
        let lines = try await recognizeLines(image, using: initial)
        guard initial.recognitionLevel == .fast else { return (lines, .accurate) }

        let needsFallback: Bool
        if lines.isEmpty {
            let regions = try await DetectTextRectanglesRequest().perform(on: image)
            needsFallback = !regions.isEmpty
        } else {
            // Fast Vision can report 0.5 even for clean English, so retry only weak detections.
            needsFallback = lines.reduce(0) { $0 + $1.confidence } / Float(lines.count) < 0.3
        }
        guard needsFallback else { return (lines, .fast) }
        let accurate = try recognitionRequest(language: request.language, mode: .accurate,
                                              preferredLanguages: request.preferredLanguages)
        return (try await recognizeLines(image, using: accurate), .accurate)
    }

    package static func recognitionRequest(language: String, mode: OCRMode, preferredLanguages: [String] = []) throws -> RecognizeTextRequest {
        var request = RecognizeTextRequest()
        request.recognitionLevel = mode == .fast ? .fast : .accurate
        if language == "auto" {
            request.automaticallyDetectsLanguage = true
            if !preferredLanguages.isEmpty {
                let ordered = RecognitionLanguages.ocrPriority(downloadedLanguages: preferredLanguages,
                    supportedLanguages: request.supportedRecognitionLanguages.map(RecognitionLanguages.ocrIdentifier))
                if !ordered.isEmpty { request.recognitionLanguages = ordered.map(Locale.Language.init(identifier:)) }
            }
        } else {
            let selected = Locale.Language(identifier: language)
            if !request.supportedRecognitionLanguages.contains(selected) {
                guard mode == .fast else { throw UnsupportedLanguage() }
                request.recognitionLevel = .accurate
                guard request.supportedRecognitionLanguages.contains(selected) else { throw UnsupportedLanguage() }
            }
            request.recognitionLanguages = [selected]
        }
        request.usesLanguageCorrection = request.recognitionLevel == .accurate
        return request
    }

    private static func recognizeLines(_ image: CGImage, using request: RecognizeTextRequest) async throws -> [TextLine] {
        let observations = try await request.perform(on: image)
        return observations.compactMap { observation in
            guard let text = observation.topCandidates(1).first else { return nil }
            return TextLine(text: text.string, rect: observation.boundingBox.verticallyFlipped().cgRect,
                            confidence: text.confidence)
        }
    }
}
