import Foundation

public struct TextLine: Sendable, Equatable, Codable {
    public let text: String
    public let rect: CGRect
    public let confidence: Float

    public init(text: String, rect: CGRect, confidence: Float) {
        self.text = text
        self.rect = rect
        self.confidence = confidence
    }
}

public struct TextBlock: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var source: String
    public var translation: String?
    /// Normalized coordinates with a top-left origin, relative to the captured region.
    public var rect: CGRect
    public var confidence: Float
    /// Keep the original line boxes for erasing text without filling paragraph gaps.
    public var lines: [TextLine]
    public var fontSizeHint: CGFloat?

    public init(id: UUID = UUID(), source: String, rect: CGRect, confidence: Float, lines: [TextLine] = []) {
        self.id = id
        self.source = source
        self.rect = rect
        self.confidence = confidence
        self.lines = lines
        self.fontSizeHint = nil
    }
}

public enum TextLayout {
    public static func paragraphs(from lines: [TextLine]) -> [TextBlock] {
        let ordered = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.rect.minY == $1.rect.minY ? $0.rect.minX < $1.rect.minX : $0.rect.minY < $1.rect.minY }
        var groups: [[TextLine]] = []
        for line in ordered {
            // A marker starts a new item even when adjacent list rows are tightly spaced.
            // The unmarked continuation of a wrapped item can still join it.
            if let leading = line.text.first(where: { !$0.isWhitespace }), "・•◦▪‣※".contains(leading) {
                groups.append([line])
                continue
            }
            let candidate = groups.indices.filter { index in
                guard let first = groups[index].first, let last = groups[index].last else { return false }
                let gap = line.rect.minY - last.rect.maxY
                let overlap = min(last.rect.maxX, line.rect.maxX) - max(last.rect.minX, line.rect.minX)
                let leftAligned = abs(last.rect.minX - line.rect.minX) < max(last.rect.height, line.rect.height)
                // Anchor wrapped subtitles to the first line as well as the
                // previous one so small OCR offsets cannot drift across columns.
                let tolerance = min(last.rect.height, line.rect.height) * 0.4
                let centerAligned = abs(last.rect.midX - line.rect.midX) <= tolerance
                    && abs(first.rect.midX - line.rect.midX) <= tolerance
                let rightAligned = abs(last.rect.maxX - line.rect.maxX) <= tolerance
                    && abs(first.rect.maxX - line.rect.maxX) <= tolerance
                return gap >= -min(last.rect.height, line.rect.height) * 0.25
                    && gap < min(last.rect.height, line.rect.height) * 0.55
                    && max(last.rect.height, line.rect.height) <= min(last.rect.height, line.rect.height) * 1.25
                    && overlap > min(last.rect.width, line.rect.width) * 0.4
                    && (leftAligned || ((centerAligned || rightAligned) && canWrapAlignedLine(last, into: line)))
                    && !(isNumericCell(last.text) && isNumericCell(line.text))
            }.min { left, right in
                line.rect.minY - groups[left].last!.rect.maxY < line.rect.minY - groups[right].last!.rect.maxY
            }
            if let candidate { groups[candidate].append(line) } else { groups.append([line]) }
        }
        return groups.compactMap { group in
            guard let first = group.first else { return nil }
            var source = first.text
            for (previous, line) in zip(group, group.dropFirst()) {
                if needsWordSpace(between: previous.text, and: line.text) {
                    source.append(" ")
                }
                source.append(line.text)
            }
            return TextBlock(source: source,
                             rect: group.dropFirst().reduce(first.rect) { $0.union($1.rect) },
                             confidence: group.map(\.confidence).min() ?? 0, lines: group)
        }.sorted { $0.rect.minY == $1.rect.minY ? $0.rect.minX < $1.rect.minX : $0.rect.minY < $1.rect.minY }
    }

    // Adjacent prices and scores often have exactly the same right edge.
    private static func isNumericCell(_ text: String) -> Bool {
        text.contains(where: \.isNumber) && !text.contains(where: \.isLetter)
    }

    private static func canWrapAlignedLine(_ previous: TextLine, into next: TextLine) -> Bool {
        // A short centered or trailing heading above a much wider body is not a wrap.
        guard next.rect.width <= previous.rect.width * 2 else { return false }
        // Stacked rows of inline links can share a center. One isolated middle dot
        // or hyphen is common in prose; multiple separators across both rows are stronger evidence.
        let first = separatorCount(in: previous.text)
        guard first > 0 else { return true }
        let second = separatorCount(in: next.text)
        return second == 0 || first + second < 3
    }

    private static func separatorCount(in text: String) -> Int {
        var count = 0
        for index in text.indices {
            switch text[index] {
            case "・", "･", "·", "|", "｜", "－":
                count += 1
            case "-" where index > text.startIndex && text.index(after: index) < text.endIndex:
                // An ASCII hyphen between two non-ASCII characters (or two spaces)
                // is commonly used as an inline divider. Keep ordinary hyphenated words.
                let left = text[text.index(before: index)], right = text[text.index(after: index)]
                if (!left.isASCII && !right.isASCII) || (left.isWhitespace && right.isWhitespace) { count += 1 }
            default: break
            }
            if count == 2 { break }
        }
        return count
    }

    private static func needsWordSpace(between previous: String, and next: String) -> Bool {
        guard let left = previous.last, let right = next.first, !left.isWhitespace, !right.isWhitespace else { return false }
        // Script extensions include shared marks such as ー and 。. Fullwidth
        // punctuation such as ！ uses the Common script even in Japanese text.
        let unspaced = #/[\p{scx=Hani}\p{scx=Hira}\p{scx=Kana}！？，．：；（）]/#
        if String(left).wholeMatch(of: unspaced) != nil && String(right).wholeMatch(of: unspaced) != nil { return false }

        // Kana makes the language unambiguous at mixed boundaries like 残り|3秒 and HP|を回復.
        let kana = #/[\p{sc=Hira}\p{sc=Kana}]/#
        if String(left).wholeMatch(of: kana) != nil { return !startsWithNumberOrAcronym(next) }
        if String(right).wholeMatch(of: kana) != nil { return !startsWithNumberOrAcronym(previous.reversed()) }
        return true
    }

    private static func startsWithNumberOrAcronym(_ characters: some Sequence<Character>) -> Bool {
        let token = characters.prefix(while: { $0.isASCII && ($0.isLetter || $0.isNumber) })
        return (!token.isEmpty && token.allSatisfy(\.isNumber))
            || ((2...5).contains(token.count) && token.allSatisfy(\.isUppercase))
    }
}
