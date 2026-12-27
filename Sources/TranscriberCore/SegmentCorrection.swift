import Foundation
import NaturalLanguage

extension Transcript {
    /// 換掉一句的文字。講者、起訖時間和其他句子都不變。找不到這一句或內容是空的就回傳 nil。
    public func correctingSegment(_ id: UUID, to newText: String) -> Transcript? {
        let text = SegmentCorrection.clean(newText)
        guard !text.isEmpty, let index = segments.firstIndex(where: { $0.id == id }) else { return nil }
        var copy = self
        let old = segments[index]
        guard old.text != text else { return copy }
        copy.segments[index].text = text
        copy.segments[index].words = SegmentCorrection.words(of: old, for: text)
        if let polished {
            copy.polished = polished.map { SegmentCorrection.update($0, from: old, to: text) }
        }
        return copy
    }
}

/// 使用者修改一句逐字稿時的共用處理。
public enum SegmentCorrection {
    /// 一句只能有一行，換行會弄亂 SRT 和時間軸檔。
    public static func clean(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// 從這次修改找出值得記住的詞，讓使用者確認。只改標點、刪字、補字或整句重寫時回傳 nil。
    public static func suggestedTerm(from old: String, to new: String) -> String? {
        let a = Array(clean(old)), b = Array(clean(new))
        guard var (before, after) = change(a, b) else { return nil }
        // 英文和數字以整個詞為單位，例如只改大小寫或字尾時，仍取完整的詞。
        while after.lowerBound > 0, isLatin(b[after.lowerBound - 1]),
              isLatin(b[safe: after.lowerBound]) || isLatin(a[safe: before.lowerBound]) {
            after = after.lowerBound - 1..<after.upperBound
            before = before.lowerBound - 1..<before.upperBound
        }
        while after.upperBound < b.count, isLatin(b[after.upperBound]),
              isLatin(b[safe: after.upperBound - 1]) || isLatin(a[safe: before.upperBound - 1]) {
            after = after.lowerBound..<after.upperBound + 1
            before = before.lowerBound..<before.upperBound + 1
        }
        guard a[before].contains(where: isWord), b[after].contains(where: isWord) else { return nil }
        var term = String(b[after])
        // 中文只改一部分時，補成完整的詞，例如「山胡居」改「山湖居」不要只記「湖」。
        if term.allSatisfy(Vocabulary.isHan) { term = String(b[wholeWord(around: after, in: b)]) }
        term = term.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters).union(.symbols))
        return Vocabulary(term).terms == [term] ? term : nil
    }

    /// 前後相同的部分去掉後，剩下的改動範圍。
    private static func change(_ a: [Character], _ b: [Character]) -> (Range<Int>, Range<Int>)? {
        guard a != b else { return nil }
        let limit = min(a.count, b.count)
        var head = 0
        while head < limit, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < limit - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        return (head..<a.count - tail, head..<b.count - tail)
    }

    private static func wholeWord(around range: Range<Int>, in text: [Character]) -> Range<Int> {
        let string = String(text)
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = string
        tokenizer.setLanguage(.traditionalChinese)
        var result = range
        tokenizer.enumerateTokens(in: string.startIndex..<string.endIndex) { token, _ in
            let start = string.distance(from: string.startIndex, to: token.lowerBound)
            let end = string.distance(from: string.startIndex, to: token.upperBound)
            if start < range.upperBound, range.lowerBound < end, text[start..<end].allSatisfy(Vocabulary.isHan) {
                result = min(result.lowerBound, start)..<max(result.upperBound, end)
            }
            return true
        }
        return result
    }

    /// 沒改到的字保留原本的時間，改到的部分合成一個詞，沿用原位置的起訖時間。
    static func words(of old: TranscriptSegment, for text: String) -> [TimedWord] {
        let whole = [TimedWord(text: text, start: old.start, end: old.end)]
        guard !old.words.isEmpty, old.words.map(\.text).joined() == old.text else { return whole }
        let a = Array(old.text), b = Array(text)
        guard let (before, after) = change(a, b) else { return old.words }
        var position = 0
        var first = old.words.count, last = -1, firstStart = 0, lastEnd = 0
        for (index, word) in old.words.enumerated() {
            let end = position + word.text.count
            // 純插入時沒有被換掉的字，併進插入點前後相鄰的詞。
            let touched = before.isEmpty ? position <= before.lowerBound && before.lowerBound <= end
                : position < before.upperBound && before.lowerBound < end
            if touched {
                if first == old.words.count { first = index; firstStart = position }
                last = index
                lastEnd = end
            }
            position = end
        }
        guard first <= last else { return whole }
        let middle = String(b[firstStart..<after.upperBound + (lastEnd - before.upperBound)])
        var result = Array(old.words[..<first])
        if !middle.isEmpty {
            result.append(TimedWord(text: middle, start: old.words[first].start, end: old.words[last].end))
        }
        result += old.words[(last + 1)...]
        return result.map(\.text).joined() == text ? result : whole
    }

    /// 潤飾版只在能確定位置時跟著改，不重新潤飾。
    static func update(_ paragraph: PolishedParagraph, from old: TranscriptSegment, to text: String) -> PolishedParagraph {
        guard paragraph.speaker == old.speaker, old.start >= paragraph.start - 0.01, old.end <= paragraph.end + 0.01,
              occurrences(of: old.text, in: paragraph.original) == 1 else { return paragraph }
        var copy = paragraph
        copy.original = paragraph.original.replacingOccurrences(of: old.text, with: text)
        let a = Array(old.text), b = Array(text)
        guard let (before, after) = change(a, b) else { return copy }
        if occurrences(of: old.text, in: paragraph.polished) == 1 {
            copy.polished = paragraph.polished.replacingOccurrences(of: old.text, with: text)
        } else {
            // 前後各帶兩個字定位，避免改到別處相同的字。
            let lead = max(0, before.lowerBound - 2), trail = min(2, a.count - before.upperBound)
            let from = String(a[lead..<before.upperBound + trail]), to = String(b[lead..<after.upperBound + trail])
            if occurrences(of: from, in: paragraph.polished) == 1 {
                copy.polished = paragraph.polished.replacingOccurrences(of: from, with: to)
            }
        }
        return copy
    }

    private static func occurrences(of part: String, in text: String) -> Int {
        part.isEmpty ? 0 : text.components(separatedBy: part).count - 1
    }

    private static func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber }
    private static func isLatin(_ c: Character?) -> Bool {
        guard let c else { return false }
        return c.isASCII && (c.isLetter || c.isNumber)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
