import Carbon
import Foundation
import LineLensCore

struct KeyboardShortcut: Codable, Equatable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32
    var key: String

    func hasSameCombination(as other: KeyboardShortcut) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }

    var label: String {
        var prefix = ""
        if modifiers & UInt32(controlKey) != 0 { prefix += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { prefix += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { prefix += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { prefix += "⌘" }
        return prefix + key.uppercased()
    }

    static let capture = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_L),
                                          modifiers: UInt32(controlKey | optionKey), key: "L")
}

enum ResultPresentation: String, CaseIterable, Codable, Identifiable {
    case panel, overlay, both
    var id: String { rawValue }
    var title: String {
        switch self { case .panel: "결과 창"; case .overlay: "번역 화면"; case .both: "둘 다" }
    }
}

enum OverlayStyle: String, CaseIterable, Codable, Identifiable {
    case cover, inPlace, below
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cover: "이미지 속 글자 바꾸기"
        case .inPlace: "원문 위치에 번역 덮기"
        case .below: "원문 아래 번역 상자"
        }
    }
}

enum OverlayTextColor: String, CaseIterable, Codable, Identifiable, Sendable {
    case automatic, highContrast
    var id: String { rawValue }
    var title: String { self == .automatic ? "자동" : "고대비" }
}

enum TranslationQuality: String, CaseIterable, Codable, Identifiable, Sendable {
    case speed, quality
    var id: String { rawValue }
    var title: String { self == .speed ? "속도 우선" : "품질 우선" }
}

enum TextRecognitionSource: String, CaseIterable, Codable, Identifiable, Sendable {
    case automatic, ocr
    var id: String { rawValue }
    var title: String { self == .automatic ? "자동 · 앱 텍스트 우선" : "화면 OCR" }
}

enum WindowCaptureMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case direct, screenRegion
    var id: String { rawValue }
    var title: String { self == .direct ? "창 직접 캡처" : "창 영역 캡처" }
}

struct AppSettings: Codable, Equatable {
    var translationEnabled = true
    var ocrLanguage = "auto"
    var ocrMode: OCRMode = .fast
    var recognitionSource: TextRecognitionSource = .automatic
    var windowCaptureMode: WindowCaptureMode = .direct
    var translationQuality: TranslationQuality = .speed
    var livePreview = true
    var sourceLanguage = "auto"
    var targetLanguage = "ko"
    var downloadedTranslationLanguagesOnly = false
    var automaticRefresh = true
    var refreshInterval: Double = 2
    var presentation: ResultPresentation = .overlay
    var overlayStyle: OverlayStyle = .cover
    var overlayTextColor: OverlayTextColor = .automatic
    var optionHoldToPeek = true
    var excludeBrowserLinkStatus = false
    var alwaysShowResults = false
    var pinResults = true
    var captureShortcut: KeyboardShortcut? = .capture
    var stopShortcut: KeyboardShortcut?
    var peekShortcut: KeyboardShortcut?

    var showsResultsOnSelection: Bool { alwaysShowResults || presentation != .overlay }

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: "settings"),
              let settings = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return settings
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: "settings") }
    }
}

// Decode new preferences independently so adding settings never discards saved
// language, shortcuts or display preferences from earlier releases.
extension AppSettings {
    private enum CodingKeys: String, CodingKey {
        case translationEnabled, ocrLanguage, ocrMode, recognitionSource, translationQuality, livePreview
        case sourceLanguage, targetLanguage, automaticRefresh, refreshInterval, presentation, overlayStyle
        case overlayTextColor, downloadedTranslationLanguagesOnly
        case windowCaptureMode
        case optionHoldToPeek, peekShortcut
        case excludeBrowserLinkStatus, alwaysShowResults, pinResults, captureShortcut, stopShortcut
    }

    init(from decoder: any Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        translationEnabled = try values.decodeIfPresent(Bool.self, forKey: .translationEnabled) ?? translationEnabled
        ocrLanguage = try values.decodeIfPresent(String.self, forKey: .ocrLanguage) ?? ocrLanguage
        ocrMode = (try values.decodeIfPresent(String.self, forKey: .ocrMode)).flatMap(OCRMode.init(rawValue:)) ?? .fast
        recognitionSource = (try values.decodeIfPresent(String.self, forKey: .recognitionSource)).flatMap(TextRecognitionSource.init(rawValue:)) ?? .automatic
        windowCaptureMode = (try values.decodeIfPresent(String.self, forKey: .windowCaptureMode)).flatMap(WindowCaptureMode.init(rawValue:)) ?? .direct
        translationQuality = (try values.decodeIfPresent(String.self, forKey: .translationQuality)).flatMap(TranslationQuality.init(rawValue:)) ?? .speed
        livePreview = try values.decodeIfPresent(Bool.self, forKey: .livePreview) ?? livePreview
        sourceLanguage = try values.decodeIfPresent(String.self, forKey: .sourceLanguage) ?? sourceLanguage
        targetLanguage = try values.decodeIfPresent(String.self, forKey: .targetLanguage) ?? targetLanguage
        downloadedTranslationLanguagesOnly = try values.decodeIfPresent(Bool.self, forKey: .downloadedTranslationLanguagesOnly) ?? downloadedTranslationLanguagesOnly
        automaticRefresh = try values.decodeIfPresent(Bool.self, forKey: .automaticRefresh) ?? automaticRefresh
        refreshInterval = try values.decodeIfPresent(Double.self, forKey: .refreshInterval) ?? refreshInterval
        presentation = try values.decodeIfPresent(ResultPresentation.self, forKey: .presentation) ?? presentation
        overlayStyle = try values.decodeIfPresent(OverlayStyle.self, forKey: .overlayStyle) ?? overlayStyle
        // Earlier builds stored a mode alongside custom RGB values. Retain supported
        // modes and use automatic for retired custom colors without resetting other settings.
        struct LegacyColor: Decodable { let mode: OverlayTextColor }
        overlayTextColor = (try? values.decode(OverlayTextColor.self, forKey: .overlayTextColor))
            ?? (try? values.decode(LegacyColor.self, forKey: .overlayTextColor).mode) ?? .automatic
        optionHoldToPeek = try values.decodeIfPresent(Bool.self, forKey: .optionHoldToPeek) ?? optionHoldToPeek
        excludeBrowserLinkStatus = try values.decodeIfPresent(Bool.self, forKey: .excludeBrowserLinkStatus) ?? excludeBrowserLinkStatus
        alwaysShowResults = try values.decodeIfPresent(Bool.self, forKey: .alwaysShowResults) ?? alwaysShowResults
        pinResults = try values.decodeIfPresent(Bool.self, forKey: .pinResults) ?? pinResults
        // Legacy encoders omitted nil shortcuts in otherwise complete settings.
        if values.contains(.captureShortcut) || values.contains(.translationEnabled) {
            captureShortcut = try values.decodeIfPresent(KeyboardShortcut.self, forKey: .captureShortcut)
        }
        stopShortcut = try values.decodeIfPresent(KeyboardShortcut.self, forKey: .stopShortcut)
        peekShortcut = try values.decodeIfPresent(KeyboardShortcut.self, forKey: .peekShortcut)
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(translationEnabled, forKey: .translationEnabled)
        try values.encode(ocrLanguage, forKey: .ocrLanguage)
        try values.encode(ocrMode, forKey: .ocrMode)
        try values.encode(recognitionSource, forKey: .recognitionSource)
        try values.encode(windowCaptureMode, forKey: .windowCaptureMode)
        try values.encode(translationQuality, forKey: .translationQuality)
        try values.encode(livePreview, forKey: .livePreview)
        try values.encode(sourceLanguage, forKey: .sourceLanguage)
        try values.encode(targetLanguage, forKey: .targetLanguage)
        try values.encode(downloadedTranslationLanguagesOnly, forKey: .downloadedTranslationLanguagesOnly)
        try values.encode(automaticRefresh, forKey: .automaticRefresh)
        try values.encode(refreshInterval, forKey: .refreshInterval)
        try values.encode(presentation, forKey: .presentation)
        try values.encode(overlayStyle, forKey: .overlayStyle)
        try values.encode(overlayTextColor, forKey: .overlayTextColor)
        try values.encode(optionHoldToPeek, forKey: .optionHoldToPeek)
        try values.encode(excludeBrowserLinkStatus, forKey: .excludeBrowserLinkStatus)
        try values.encode(alwaysShowResults, forKey: .alwaysShowResults)
        try values.encode(pinResults, forKey: .pinResults)
        // Explicit null distinguishes an intentionally removed shortcut from a new setting.
        try values.encode(captureShortcut, forKey: .captureShortcut)
        try values.encode(stopShortcut, forKey: .stopShortcut)
        try values.encode(peekShortcut, forKey: .peekShortcut)
    }
}
