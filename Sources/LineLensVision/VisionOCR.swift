import CoreGraphics
import LineLensCore
import Vision

package enum VisionOCR {
    package struct UnsupportedLanguage: Error {}

    package static func recognize(_ image: CGImage, request: OCRWorkerRequest) throws -> ([TextLine], OCRMode) {
        var mode = request.mode
        // Fast Vision supports fewer scripts. Use accurate OCR when an explicitly selected language needs it.
        if mode == .fast, request.language != "auto" {
            let fast = VNRecognizeTextRequest()
            fast.recognitionLevel = .fast
            if (try? fast.supportedRecognitionLanguages().contains(request.language)) != true { mode = .accurate }
        }
        var lines = try recognizeLines(image, language: request.language, mode: mode, preferredLanguages: request.preferredLanguages)
        if mode == .fast {
            // Fast Vision can report 0.5 even for clean English, so retry only weak detections.
            let needsFallback = lines.isEmpty ? try containsText(image)
                : lines.map(\.confidence).reduce(0, +) / Float(lines.count) < 0.3
            if needsFallback {
                mode = .accurate
                lines = try recognizeLines(image, language: request.language, mode: mode, preferredLanguages: request.preferredLanguages)
            }
        }
        return (lines, mode)
    }

    package static func recognitionRequest(language: String, mode: OCRMode, preferredLanguages: [String] = []) throws -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = mode == .fast ? .fast : .accurate
        request.usesLanguageCorrection = mode == .accurate
        if language == "auto" {
            request.automaticallyDetectsLanguage = true
            if !preferredLanguages.isEmpty {
                let ordered = RecognitionLanguages.ocrPriority(downloadedLanguages: preferredLanguages,
                    supportedLanguages: try request.supportedRecognitionLanguages())
                if !ordered.isEmpty { request.recognitionLanguages = ordered }
            }
        } else {
            guard try request.supportedRecognitionLanguages().contains(language) else { throw UnsupportedLanguage() }
            request.recognitionLanguages = [language]
        }
        return request
    }

    private static func containsText(_ image: CGImage) throws -> Bool {
        let request = VNDetectTextRectanglesRequest()
        try VNImageRequestHandler(cgImage: image).perform([request])
        return !(request.results ?? []).isEmpty
    }

    private static func recognizeLines(_ image: CGImage, language: String, mode: OCRMode, preferredLanguages: [String]) throws -> [TextLine] {
        let request = try recognitionRequest(language: language, mode: mode, preferredLanguages: preferredLanguages)
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            return TextLine(text: text.string, rect: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height),
                            confidence: text.confidence)
        }
    }
}
