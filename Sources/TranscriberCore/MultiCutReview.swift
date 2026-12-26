import Foundation

/// Compare the same phrase with two different amounts of surrounding audio.
/// Limit the work to likely ambiguities. No reference text is sent to Qwen.
struct MultiCutReview {
    typealias Clip = QwenWorker.Chunk
    typealias Window = QwenWorker.Window
    typealias Edit = PrecisionAlignment.Alternative
    let span: Range<Int>
    let original: String
    let choices: Set<String>
    let left: String
    let right: String
    let windows: [Window]

    init?(_ alignment: PrecisionAlignment, span: Range<Int>, choices: Set<String>,
          chunk: Clip, duration: Double, cuts: [Int]) {
        let text = alignment.text
        guard span.lowerBound >= 2, span.upperBound + 2 <= text.count,
              !choices.isEmpty, chunk.end > chunk.start else { return nil }
        let old = String(text[span])
        let prefix = String(text[..<span.lowerBound].filter { $0.isLetter || $0.isNumber }.suffix(4))
        let suffix = String(text[span.upperBound...].filter { $0.isLetter || $0.isNumber }.prefix(4))
        guard prefix.count >= 2, suffix.count >= 2,
              !["叫", "姓", "這位", "我是", "名叫"].contains(where: prefix.hasSuffix),
              !["先生", "小姐", "老師", "主任", "經理", "同學"].contains(where: suffix.hasPrefix)
        else { return nil }
        let t = alignment.time(at: span.lowerBound)
        let length = chunk.end - chunk.start
        // A noun between two particles is easily clipped by the nearest
        // fixed boundary. Keep the noun near the centre of both replays.
        let noun = old.count == 2 && choices.count == 1 && prefix.hasSuffix("的") && suffix.hasPrefix("的")
        let slices = noun && t >= 5 && t+6 <= duration
            ? [Window(start: t-3, end: t+4), Window(start: t-5, end: t+6)]
            : cuts.map { count -> Window in
            let width = length / Double(count)
            let index = max(0, min(count - 1, Int((t - chunk.start) / width)))
            let margin = min(1.5, (13.98 - width) / 2)
            let a = chunk.start + Double(index) * width
            return Window(start: max(0, a-margin), end: min(duration, a+width+margin))
        }
        guard slices.count == 2,
              slices.allSatisfy({ $0.start <= t-0.6 && $0.end >= t+0.8 && $0.end-$0.start <= 14 }),
              abs(slices[0].start-slices[1].start) + abs(slices[0].end-slices[1].end) > 1
        else { return nil }
        windows = slices
        original = old
        self.span = span
        self.choices = choices
        left = String(prefix.suffix(2))
        right = String(suffix.prefix(2))
    }

    func accepted(_ responses: [Clip], in current: [Character]) -> Edit? {
        guard responses.count == 2, current.count >= span.upperBound,
              String(current[span]) == original,
              current[..<span.lowerBound].filter({ $0.isLetter || $0.isNumber }).suffix(2).elementsEqual(left),
              current[span.upperBound...].filter({ $0.isLetter || $0.isNumber }).prefix(2).elementsEqual(right)
        else { return nil }
        // Pronouns are homophones in Mandarin. Ignore their written form
        // only in the anchors, never use that equivalence as a replacement.
        func key(_ s: String) -> String {
            String(s.filter { $0.isLetter || $0.isNumber }.map { "它她".contains($0) ? Character("他") : $0 })
        }
        let lines = responses.map { key($0.text) }
        let left = key(self.left), right = key(self.right)
        guard !lines.contains(where: { $0.contains(left + key(original) + right) }) else { return nil }
        let votes = choices.filter { term in
            term.count == span.count && term != original &&
            lines.allSatisfy { $0.contains(left + term + right) }
        }
        guard votes.count == 1, let match = votes.first else { return nil }
        return Edit(range: span, replacement: match)
    }

    /// Only use the frozen draft to find terms repeated in *other* chunks.
    static func plan(_ alignments: [PrecisionAlignment], chunks: [Clip]) -> [Int: [Self]] {
        guard let duration = chunks.last?.end, duration > 14,
              let lexicon = ChineseLexicon.shared else { return [:] }
        var terms = [Character: [String: [Int]]]()
        for (i, a) in alignments.enumerated() where a.text.count > 1 {
            for j in 1..<a.text.count {
                let term = String(a.text[(j-1)...j])
                guard PrecisionAlignment.unprotected(term),
                      let score = lexicon.score(of: term), score < -3.6 else { continue }
                terms[a.text[j-1], default: [:]][term, default: []].append(i)
            }
        }
        var result = [Int: [Self]]()
        for (i, a) in alignments.enumerated() where !a.contextGaps.isEmpty && a.text.count > 5 {
            let text = a.text
            func add(_ span: Range<Int>, _ choices: Set<String>, cuts: [Int] = [3,5]) {
                guard result[i, default: []].count < 2,
                      !result[i, default: []].contains(where: { $0.span.overlaps(span) }),
                      let check = Self(a, span: span, choices: choices,
                                       chunk: chunks[i], duration: duration, cuts: cuts) else { return }
                result[i, default: []].append(check)
            }
            // A pronoun on both sides of a question can be a missed reply.
            for j in 2..<(text.count-2) where "我你他".contains(text[j]) &&
                "？?".contains(text[j-1]) && text[j-2] == text[j] {
                add(j..<(j+1), ["好", "對", "嗯"], cuts: [2,3])
            }
            // A repeated syllable in the second transcript can put a
            // connective one character out of alignment.
            let links: Set<String> = ["當然", "然後", "可能", "其實", "因為", "如果", "所以", "而且"]
            for gap in a.contextGaps where gap.span.count == 1 && gap.span.lowerBound > 0 {
                let j = gap.span.lowerBound
                let span = (j-1)..<(j+1)
                if gap.apple.first == text[j-1], links.contains(String(text[span])) {
                    add(span, links.subtracting([String(text[span])]))
                }
            }
            for j in 1..<text.count {
                guard let group = terms[text[j-1]], group.count > 1 else { continue }
                let span = (j-1)..<(j+1)
                let source = String(text[span])
                guard let here = group[source],
                      !source.contains(where: { "的我你他它她這那來去想做啊為".contains($0) }) else { continue }
                let count = here.filter { abs($0-i) <= 5 }.count
                guard count <= 2 else { continue }
                let alternatives = group.filter { other, places in
                    guard other != source, !other.contains(where: { "的我你他它她這那來去想做啊為".contains($0) }) else { return false }
                    let nearby = places.filter { $0 != i && abs($0-i) <= 5 }
                    return nearby.count >= 3 * count && Set(nearby).count >= 2
                }
                if alternatives.count == 1 { add(span, Set(alternatives.keys)) }
            }
        }
        return result
    }
}
