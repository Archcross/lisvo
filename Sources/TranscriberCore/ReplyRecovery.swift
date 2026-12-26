import Foundation

/// Time-only requests. The recognizer never receives proposed words or the transcript.
enum ReplyRecovery {
    struct Gap: Encodable {
        let start, end: Double
        let handoff: Bool
        let segment, word: Int

        var pause = false
        var restart = false
        var focused = false
        var sequence = false
        var bridge = false
        var boundary: Double?
        enum CodingKeys: CodingKey { case start, end, handoff, pause, restart, focused, sequence, bridge, boundary }
    }

    struct Reading: Decodable {
        let index, total: Int
        let text, context: String
        var extended: Bool?
        var across: [String]?
        var bridge: [String]?
    }

    private static func letters(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func plan(_ segments: [TranscriptSegment], boundaries: [Double] = [], focused: Bool = false) -> [Gap] {
        var result = [Gap]()
        var prior: (word: TimedWord, speaker: String?)?
        for (i, segment) in segments.enumerated() {
            guard segment.words.map(\.text).joined() == segment.text else {
                prior = nil
                continue
            }
            for (j, word) in segment.words.enumerated() where !letters(word.text).isEmpty {
                defer { prior = (word, segment.speaker) }
                guard let prior, word.start >= prior.word.end - 0.001 else { continue }
                // A long Apple alignment can include the preceding reply. Reserve
                // the last syllable for the word that owns this time range.
                let a = prior.word.end
                let b = word.end - word.start > 0.42 ? word.end - 0.16 : word.start
                guard a >= 0.3, (0.30...7).contains(b-a) else { continue }
                let changes = prior.speaker != nil && segment.speaker != nil && prior.speaker != segment.speaker
                let pause = prior.word.text.last?.isPunctuation == true
                let restart = (0.34...0.9).contains(b-a) && ["哦", "喔", "嗯", "啊", "對"].contains(letters(word.text))
                // Review a pause straddling an actual Qwen cut, never a
                // punctuation-only boundary inferred from the transcript.
                var boundary: Double?
                if j == 0, pause, (0.35...1.6).contains(word.start-a),
                   ["好","那","然後","所以","第","但是","可是","因為"].contains(where: letters(segment.text).hasPrefix) {
                    boundary = boundaries.first { $0 >= a && $0 <= word.start && word.start-$0 <= 0.35 }
                }
                let bridge = (0.42...1.30).contains(word.end - word.start)
                    && prior.word.end - prior.word.start >= 0.32 && word.start - a < 0.25
                    && ["喔","哦","嗯","啊","欸","哎"].contains(letters(word.text))
                result.append(Gap(start: a, end: min(a+2.4, b), handoff: changes, segment: i, word: j,
                                  pause: pause, restart: restart, focused: focused, sequence: true, bridge: bridge, boundary: focused ? nil : boundary))
            }
        }
        return result
    }

    static func accepts(_ reading: Reading, left: String, right: String) -> Bool {
        let term = letters(reading.text)
        guard !term.isEmpty, !left.isEmpty, !right.isEmpty else { return false }
        if reading.extended == true && term == "好" {
            return reading.context == "好" && !left.hasSuffix("好") && !right.hasPrefix("好")
        }
        if reading.extended == true && (4...6).contains(term.count) && term.count.isMultiple(of: 2) {
            let unit = String(term.prefix(term.count / 2))
            if unit + unit == term {
                return Set(unit).count >= 2 && left.hasSuffix(unit) && !left.hasSuffix(term) &&
                    !right.hasPrefix(unit) && right.count >= 2 &&
                    term.allSatisfy { $0 >= "一" && $0 <= "鿿" && !"零一二三四五六七八九十百千萬億兩不沒無非".contains($0) } &&
                    letters(reading.context).contains(unit + term + String(right.prefix(2)))
            }
        }
        if ["嗯", "嗯哼", "嗯嗯", "嗯嗯嗯", "ok"].contains(term) {
            let nearby = String(left.suffix(3)) + String(right.prefix(3))
            if term == "ok" { return !nearby.contains("ok") }
            return !left.suffix(2).contains("嗯") && !right.prefix(2).contains("嗯")
        }
        // Genuine echoes need both copies plus their right context, and the
        // earlier copy must already be present exactly once at this boundary.
        guard (2...5).contains(term.count), Set(term).count >= 2, left.hasSuffix(term),
              !left.hasSuffix(term+term), !right.hasPrefix(term), right.count >= 2,
              term.allSatisfy({ $0 >= "一" && $0 <= "鿿" && !"零一二三四五六七八九十百千萬億兩不沒".contains($0) })
        else { return false }
        return letters(reading.context).contains(term + term + String(right.prefix(2)))
    }

    static func crossBoundary(_ lines: [String], left: String, right: String) -> String? {
        guard lines.count == 3, left.count >= 2, right.count >= 2 else { return nil }
        let a = String(left.suffix(2)), b = String(right.prefix(2))
        let matches = ["ok", "對"].filter { reply in
            !a.contains(reply) && !b.contains(reply) &&
            lines.filter { letters($0).components(separatedBy: a + reply + b).count == 2 }.count >= 2
        }
        guard matches.count == 1 else { return nil }
        return matches[0] == "ok" ? "OK" : matches[0]
    }

    /// Keep the two sides in their original order. Replies that lack an
    /// independent speaker assignment remain editable as unknown speakers.
    static func merge(_ readings: [Reading], gaps: [Gap], into segments: inout [TranscriptSegment]) -> Int {
        var accepted = [Int: [Int: (Gap, String)]]()
        var count = 0
        for reading in readings where gaps.indices.contains(reading.index) {
            var gap = gaps[reading.index]
            let i = gap.segment, j = gap.word
            guard segments.indices.contains(i), segments[i].words.indices.contains(j),
                  accepted[i]?[j] == nil else { continue }
            let words = segments[i].words
            let left = letters(j > 0 ? words[..<j].suffix(10).map(\.text).joined() : (i > 0 ? segments[i-1].text : ""))
            let right = letters(words[j...].prefix(5).map(\.text).joined())
            var insertion = reading.text
            if gap.bridge, insertion.isEmpty, let readings = reading.bridge {
                // When a hesitation ends the line, the second anchor can be
                // on the next line. Do not span a silence or a missing word.
                var anchor = right
                if right.count == 1, i+1 < segments.count,
                   abs(segments[i+1].start - segments[i].end) < 0.25 {
                    anchor += letters(segments[i+1].text)
                }
                guard let term = SequenceRecovery.bridge(readings, left: left, right: anchor,
                                                         duration: gap.end - gap.start) else { continue }
                insertion = term
            } else if gap.sequence && (insertion == "OKOK" || (!reading.context.isEmpty && ["嗯嗯", "嗯嗯嗯"].contains(insertion))) {
                guard SequenceRecovery.repeated(insertion, context: reading.context, left: left, right: right),
                      insertion == "OKOK" || accepts(reading, left: left, right: right) else { continue }
            } else if gap.focused {
                guard ["嗯", "嗯哼", "嗯嗯", "嗯嗯嗯", "OK"].contains(insertion),
                      accepts(reading, left: left, right: right) else { continue }
            } else if insertion.isEmpty {
                guard gap.boundary != nil, j == 0, let lines = reading.across,
                      let reply = crossBoundary(lines, left: left, right: right),
                      words[j].start > gap.start else { continue }
                // Do not move the start of the following word or infer a speaker.
                gap = Gap(start: gap.start, end: words[j].start, handoff: false, segment: i, word: j)
                insertion = reply
            } else if reading.extended == true, gap.restart, reading.context == reading.text,
               ["因為", "所以", "然後", "可是", "其實", "就是"].contains(where: insertion.hasPrefix) {
                // The two wider windows must end with the next two real words.
                guard right.count >= 2, insertion.hasSuffix(String(right.prefix(2))) else { continue }
                insertion = String(insertion.dropLast(2))
                guard (2...5).contains(insertion.count), !left.hasSuffix(insertion),
                      insertion.allSatisfy({ $0 >= "一" && $0 <= "鿿" && !"零一二三四五六七八九十百千萬億兩不沒無非否".contains($0) })
                else { continue }
            } else {
                guard accepts(reading, left: left, right: right) else { continue }
            }
            if j > 0, let last = left.last, let first = right.first,
               words[j-1].text.last?.isLetter == true,
               ChineseLexicon.shared?.score(of: String([last, first])) != nil { continue }
            accepted[i, default: [:]][j] = (gap, insertion)
            count += 1
        }
        guard count > 0 else { return 0 }
        var output = [TranscriptSegment]()
        for (i, segment) in segments.enumerated() {
            guard let edits = accepted[i] else { output.append(segment); continue }
            var remainder = segment.words
            var start = 0
            func emit(_ end: Int) {
                guard end > start else { return }
                let words = Array(remainder[start..<end])
                output.append(TranscriptSegment(id: start == 0 ? segment.id : UUID(),
                    start: remainder[start].start, end: remainder[end-1].end,
                    text: words.map(\.text).joined(), speaker: segment.speaker, words: words))
            }
            for j in edits.keys.sorted() {
                guard let (gap, text) = edits[j] else { continue }
                emit(j)
                let word = TimedWord(text: text, start: gap.start, end: gap.end)
                output.append(TranscriptSegment(start: gap.start, end: gap.end, text: text,
                    speaker: gap.handoff && !gap.focused ? segment.speaker : nil, words: [word]))
                remainder[j].start = max(remainder[j].start, gap.end)
                start = j
            }
            emit(remainder.count)
        }
        segments = output
        return count
    }
}
