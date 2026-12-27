import Foundation

/// 使用者自填的人名、部門與術語。程式不內建任何詞，也不從轉錄結果自動加入。
public struct Vocabulary: Sendable, Equatable {
    /// 詞太多會拖慢辨識，也會讓辨識器偏向不相干的詞。
    public static let limit = 60

    public let terms: [String]
    /// 填了但不會使用的數量：長度不符、重複、含不支援的符號或超過上限。
    public let ignored: Int

    public init(_ text: String = "") {
        let items = text.components(separatedBy: CharacterSet(charactersIn: "、，,；;\t").union(.newlines))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var seen = Set<String>(), accepted = [String]()
        for item in items where accepted.count < Self.limit {
            let han = item.allSatisfy(Self.isHan)
            let latin = item.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || " -".contains($0)) }
                && item.contains(where: \.isLetter)
            guard (2...20).contains(item.count), han || latin,
                  Self.key(item).count >= 2, seen.insert(Self.key(item)).inserted else { continue }
            accepted.append(item)
        }
        terms = accepted
        ignored = items.count - accepted.count
    }

    /// 把新詞加在最前面。超過數量上限時，先用最近加入的詞。已經有同一個詞就移到最前面，並採用新的寫法。
    public static func adding(_ term: String, to text: String) -> String? {
        guard Vocabulary(term).terms == [term] else { return nil }
        let rest = text.components(separatedBy: CharacterSet(charactersIn: "、，,；;\t").union(.newlines))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && key($0) != key(term) }
        return ([term] + rest).joined(separator: "\n")
    }

    var prompt: String { terms.joined(separator: "、") }

    static func isHan(_ c: Character) -> Bool { c >= "一" && c <= "鿿" }
    static func key(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
}

/// 帶常用詞重聽後，只採用「原文某處換成常用詞」的差異。
/// 重聽稿的其他增刪改一律不採用，因為帶提示的辨識比較容易漏字。
enum VocabularyReview {
    private struct Letter {
        let value: Character
        let line: Int
        let word: Int
    }

    /// 回傳替換了幾處。每處左右各兩個字都要和原稿相同，且落在同一句、同一位置。
    static func apply(_ replay: String, vocabulary: Vocabulary, to lines: inout [TranscriptSegment]) -> Int {
        var letters = [Letter]()
        for (i, line) in lines.enumerated() where line.words.map(\.text).joined() == line.text {
            for (j, word) in line.words.enumerated() {
                letters += Vocabulary.key(word.text).map { Letter(value: $0, line: i, word: j) }
            }
        }
        let old = letters.map(\.value), new = Array(Vocabulary.key(replay))
        guard !old.isEmpty, !new.isEmpty, max(old.count, new.count) <= 900 else { return 0 }
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let j, _, _): inserted.insert(j)
            }
        }
        let match = Dictionary(uniqueKeysWithValues: zip(new.indices.filter { !inserted.contains($0) },
                                                         old.indices.filter { !removed.contains($0) }))
        var edits = [(range: Range<Int>, term: String)]()
        for term in vocabulary.terms {
            let key = Array(Vocabulary.key(term))
            guard new.count >= key.count + 4 else { continue }
            for s in 2...(new.count - key.count - 2) where new[s..<s+key.count].elementsEqual(key) {
                let e = s + key.count
                guard let l = match[s-1], match[s-2] == l-1, let r = match[e], match[e+1] == r+1, l+1 < r else { continue }
                let range = l+1..<r
                guard plausible(String(old[range]), String(key)) else { continue }
                // 不從英文單字中間切開，例如把 reopen 的 open 換掉。
                if latin(old[l]) && latin(old[l+1]) || latin(old[r-1]) && latin(old[r]) { continue }
                edits.append((range, term))
            }
        }
        // 同一位置有多個詞時採用較長的，例如「山湖居」先於「山湖」。
        var chosen = [(range: Range<Int>, term: String)]()
        for edit in edits.sorted(by: { ($0.term.count, $0.range.lowerBound) > ($1.term.count, $1.range.lowerBound) })
        where !chosen.contains(where: { $0.range.overlaps(edit.range) }) { chosen.append(edit) }
        var count = 0
        for edit in chosen.sorted(by: { $0.range.lowerBound > $1.range.lowerBound })
        where replace(letters[edit.range], with: edit.term, in: &lines) { count += 1 }
        return count
    }

    /// 中文換中文要等長，且每個不同的字聲母或韻母相近，避免把「紅茶」改成讀音對不上的「綠茶」。
    /// 牽涉英文時讀音無法逐字比，只限制長度。
    static func plausible(_ old: String, _ term: String) -> Bool {
        guard old != term, !old.contains(term) else { return false }
        guard old.allSatisfy(Vocabulary.isHan), term.allSatisfy(Vocabulary.isHan) else {
            return !old.contains(where: \.isNumber) && old.count <= max(6, term.count * 2)
        }
        guard old.count == term.count, let lexicon = ChineseLexicon.shared else { return false }
        return zip(old, term).allSatisfy { a, b in
            a == b || lexicon.readings(ofCharacter: a).contains { x in
                lexicon.readings(ofCharacter: b).contains { near(x, $0) }
            }
        }
    }

    private static func latin(_ c: Character) -> Bool { c.isASCII && c.isLetter }

    private static func near(_ a: String, _ b: String) -> Bool {
        let (x, y) = (parts(a), parts(b))
        return (!x.initial.isEmpty && x.initial == y.initial) || x.final == y.final
    }

    private static func parts(_ reading: String) -> (initial: String, final: String) {
        let merged = reading.filter { !"ˊˇˋ˙".contains($0) }.map { c -> Character in
            ["ㄓ": "ㄗ", "ㄔ": "ㄘ", "ㄕ": "ㄙ", "ㄥ": "ㄣ", "ㄤ": "ㄢ", "ㄌ": "ㄋ", "ㄏ": "ㄈ"][c] ?? c
        }
        let initials = "ㄅㄆㄇㄈㄉㄊㄋㄍㄎㄐㄑㄒㄖㄗㄘㄙ"
        let initial = merged.prefix { initials.contains($0) }
        return (String(initial), String(merged.dropFirst(initial.count)))
    }

    private static func replace(_ span: ArraySlice<Letter>, with term: String, in lines: inout [TranscriptSegment]) -> Bool {
        guard let first = span.first, let last = span.last, first.line == last.line else { return false }
        let words = lines[first.line].words[first.word...last.word]
        let joined = words.map(\.text).joined()
        guard Vocabulary.key(joined) == String(span.map(\.value)) else { return false }
        func mark(_ c: Character) -> Bool { !(c.isLetter || c.isNumber) }
        let head = String(joined.prefix(while: mark)), tail = String(joined.reversed().prefix(while: mark).reversed())
        // 詞中間有標點表示原稿在這裡斷開，不合併。
        guard !joined.dropFirst(head.count).dropLast(tail.count).contains(where: { mark($0) && !$0.isWhitespace }) else { return false }
        let item = TimedWord(text: head + term + tail, start: words.first!.start, end: words.last!.end)
        lines[first.line].words.replaceSubrange(first.word...last.word, with: [item])
        lines[first.line].text = lines[first.line].words.map(\.text).joined()
        return true
    }
}
