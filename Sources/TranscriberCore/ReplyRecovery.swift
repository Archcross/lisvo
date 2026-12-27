import Foundation

/// Time-only requests. The recognizer never receives proposed words or the transcript.
enum ReplyRecovery {
    struct Gap: Encodable {
        let start, end: Double
        let handoff: Bool
        let segment, word: Int

        var pause = false
        var bridge = false
        enum CodingKeys: CodingKey { case start, end, handoff, pause, bridge }
    }

    struct Reading: Decodable {
        let index, total: Int
        let text, context: String
        var bridge: [String]?
    }

    private static func letters(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func plan(_ segments: [TranscriptSegment]) -> [Gap] {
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
                let bridge = (0.42...1.30).contains(word.end - word.start)
                    && prior.word.end - prior.word.start >= 0.32 && word.start - a < 0.25
                    && ["喔","哦","嗯","啊","欸","哎"].contains(letters(word.text))
                result.append(Gap(start: a, end: min(a+2.4, b), handoff: changes, segment: i, word: j,
                                  pause: pause, bridge: bridge))
            }
        }
        return result
    }

    static func accepts(_ reading: Reading, left: String, right: String) -> Bool {
        let term = letters(reading.text)
        guard !term.isEmpty, !left.isEmpty, !right.isEmpty else { return false }
        guard ["嗯", "嗯哼", "嗯嗯", "嗯嗯嗯", "ok"].contains(term) else { return false }
        if term == "ok" { return !(String(left.suffix(3)) + String(right.prefix(3))).contains("ok") }
        return !left.suffix(2).contains("嗯") && !right.prefix(2).contains("嗯")
    }

    /// Keep the two sides in their original order. Replies have no
    /// independent speaker assignment, so they stay editable as unknown speakers.
    static func merge(_ readings: [Reading], gaps: [Gap], into segments: inout [TranscriptSegment]) -> Int {
        var accepted = [Int: [Int: (Gap, String)]]()
        var count = 0
        for reading in readings where gaps.indices.contains(reading.index) {
            let gap = gaps[reading.index]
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
            } else if insertion == "OKOK" || (!reading.context.isEmpty && ["嗯嗯", "嗯嗯嗯"].contains(insertion)) {
                guard SequenceRecovery.repeated(insertion, context: reading.context, left: left, right: right),
                      insertion == "OKOK" || accepts(reading, left: left, right: right) else { continue }
            } else {
                guard ["嗯", "嗯哼", "嗯嗯", "嗯嗯嗯", "OK"].contains(insertion),
                      accepts(reading, left: left, right: right) else { continue }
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
                    speaker: nil, words: [word]))
                remainder[j].start = max(remainder[j].start, gap.end)
                start = j
            }
            emit(remainder.count)
        }
        segments = output
        return count
    }
}
