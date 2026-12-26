import Foundation

/// A short Apple observation bounded by two matching characters on each side.
/// Qwen has to hear the new phrase independently, without seeing the proposal.
struct SpokenReview: Sendable {
    let position: Int
    let original: String
    let replacement: String
    let left: String
    let right: String
    let onset: Double

    init?(text: [Character], before: Int, after: Int, replacement: String,
          onset: Double, end: Double, previousEnd: Double, nextStart: Double) {
        guard before >= 0, after < text.count, after > before,
              onset >= previousEnd - 0.05, onset - previousEnd <= 0.25,
              end > onset, end - onset <= 0.45, nextStart - end <= 0.25,
              end <= nextStart + 0.05 else { return nil }
        let gap = text[(before + 1)..<after]
        guard !gap.contains(where: { "。！？!?；;…".contains($0) }) else { return nil }
        let indexes = gap.indices.filter { text[$0].isLetter || text[$0].isNumber }
        guard indexes.count <= 1 else { return nil }
        let source = String(indexes.map { text[$0] })
        let prefix = String(text[...before].filter { $0.isLetter || $0.isNumber }.suffix(2))
        let suffix = String(text[after...].filter { $0.isLetter || $0.isNumber }.prefix(2))
        guard prefix.count == 2, suffix.count == 2, !replacement.isEmpty,
              !prefix.hasSuffix(replacement), !suffix.hasPrefix(replacement),
              Self.eligible(source, replacement, left: prefix, right: suffix) else { return nil }
        self.position = indexes.first ?? after
        self.original = source
        self.replacement = replacement
        self.left = prefix
        self.right = suffix
        self.onset = onset
    }

    // Keep content words, names, negation and quantities out of open-ended edits.
    private static func eligible(_ old: String, _ new: String, left: String, right: String) -> Bool {
        guard old != new, (old + new).allSatisfy({ $0 >= "一" && $0 <= "鿿" }) else { return false }
        if new == "一" {
            // Fixed grammatical constructions only, never a quantity or date.
            return old.isEmpty && (["這", "那", "哪"].contains(String(left.suffix(1))) && right.hasPrefix("種")
                || right.hasPrefix("點") && !right.hasPrefix("點鐘") && !right.hasPrefix("點半")
                    && ["再", "多", "少", "有", "花"].contains(String(left.suffix(1))))
        }
        guard !(old + new).contains(where: { "零一二三四五六七八九十百千萬億兩半不沒無非別未否勿".contains($0) })
        else { return false }
        if new.count == 2 {
            return !["嗯", "啊", "哦", "喔"].contains(old)
                && ["就是", "其實", "然後", "如果", "因為", "可能", "應該", "可以", "所以", "這個", "那個"].contains(new)
        }
        guard new.count == 1 else { return false }
        if old.isEmpty {
            return "的了啊呢呀嗎吧嗯喔哦就再也很還在會能要有可把到都和我你他她它讓去來做給對是跟那這說得地才想".contains(new)
        }
        let pronouns = "我你他她它"
        if pronouns.contains(old) && pronouns.contains(new) { return false }
        return "嗯喔哦我你他她它啊有說會也".contains(old) && "我你他她它會也有人還很讓就都要的說".contains(new)
    }

    func supported(by replay: String, in reviewed: [Character]) -> Bool {
        let end = position + original.count
        guard end <= reviewed.count, String(reviewed[position..<end]) == original,
              reviewed[..<position].filter({ $0.isLetter || $0.isNumber }).suffix(2).elementsEqual(left),
              reviewed[end...].filter({ $0.isLetter || $0.isNumber }).prefix(2).elementsEqual(right)
        else { return false }
        let heard = replay.filter { $0.isLetter || $0.isNumber }
        let phrase = left + replacement + right
        return heard.contains(phrase) && !heard.contains(left + original + right)
    }

    // Recut near 8 seconds with 1.5 seconds of context on either side.
    // Neighbouring proposals in the same subinterval share one recognition.
    func window(chunk: QwenWorker.Chunk, duration: Double) -> QwenWorker.Window {
        let count = max(1, Int(ceil((chunk.end - chunk.start) / 10)))
        let size = (chunk.end - chunk.start) / Double(count)
        let part = min(count - 1, max(0, Int((onset - chunk.start) / size)))
        let start = chunk.start + Double(part) * size
        return QwenWorker.Window(start: max(0, start - 1.5), end: min(duration, start + size + 1.5))
    }
}
