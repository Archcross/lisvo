import Foundation

/// Narrow acoustic repairs. The ASR receives only time ranges. The transcript
/// is used here to check the position and number of syllables it returned.
enum SequenceRecovery {
    static func clean(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
            .replacingOccurrences(of: "喔", with: "哦")
            .replacingOccurrences(of: "裏", with: "裡")
    }

    static func repeated(_ text: String, context: String, left: String, right: String) -> Bool {
        let heard = clean(context)
        if text == "OKOK" {
            guard left.count >= 2, right.count >= 2,
                  !clean(String(left.suffix(3)) + String(right.prefix(3))).contains("ok") else { return false }
            let anchor = clean(String(left.suffix(2)) + "okok" + String(right.prefix(2)))
            return heard.components(separatedBy: anchor).count == 2
        }
        guard ["嗯嗯", "嗯嗯嗯"].contains(text), heard.hasPrefix(text) else { return false }
        let tail = String(heard.dropFirst(text.count))
        return (1...3).contains(tail.count) && clean(right).hasPrefix(tail)
    }

    static func bridge(_ readings: [String], left: String, right: String, duration: Double) -> String? {
        guard readings.count == 2, left.count >= 2, right.count >= 2 else { return nil }
        let a = clean(String(left.suffix(2))), b = clean(String(right.prefix(2)))
        guard a != b else { return nil }
        var heard: String?
        for reading in readings {
            let text = clean(reading)
            guard text.components(separatedBy: a).count == 2, text.components(separatedBy: b).count == 2,
                  let start = text.range(of: a)?.upperBound, let end = text.range(of: b)?.lowerBound,
                  start < end else { return nil }
            let candidate = String(text[start..<end])
            guard (2...5).contains(candidate.count), duration >= Double(candidate.count) * 0.09,
                  heard == nil || heard == candidate,
                  !left.hasSuffix(candidate), !right.hasPrefix(candidate),
                  candidate.allSatisfy({ $0 >= "一" && $0 <= "鿿" && !"不沒無非否未莫別勿零〇一二三四五六七八九十百千萬億兩半幾多少".contains($0) }),
                  ["的", "因為", "所以", "其實", "然後", "就是", "如果", "可是", "但是"].contains(where: candidate.hasPrefix)
            else { return nil }
            heard = candidate
        }
        return heard
    }
}

/// Require an Apple-timed prefix AND the same start in two audio-only
/// replays. Never prepend content at an internal chunk boundary.
struct OpeningReview {
    let prefix: String
    let anchor: String
    let start: Double
    let end: Double
    let windows: [QwenWorker.Window]

    init?(text: String, apple: [TimedWord], duration: Double) {
        let head = String(SequenceRecovery.clean(text).prefix(4))
        let words = apple.prefix(10).filter { !SequenceRecovery.clean($0.text).isEmpty }
        let recognized = SequenceRecovery.clean(words.map(\.text).joined())
        guard duration > 6, head.count == 4, let first = words.first, first.start >= 0, first.start < 1,
              let match = recognized.range(of: head) else { return nil }
        let term = String(recognized[..<match.lowerBound])
        guard (2...4).contains(term.count), !head.hasPrefix(term),
              term.allSatisfy({ $0 >= "一" && $0 <= "鿿" && !"不沒無非否未別勿零〇一二三四五六七八九十百千萬億兩".contains($0) }),
              ChineseLexicon.shared?.score(of: term) != nil else { return nil }
        let timing = words.flatMap { word in
            Array(repeating: word, count: SequenceRecovery.clean(word.text).count)
        }
        let last = timing[term.count-1]
        guard last.end - first.start >= 0.18, last.end < 2,
              (0...0.22).contains(timing[term.count].start - last.end) else { return nil }
        prefix = term
        anchor = head
        start = first.start
        end = last.end
        windows = [2.6, 4.0].map { QwenWorker.Window(start: 0, end: last.end + $0) }
    }

    func apply(_ clips: [QwenWorker.Chunk], to segments: inout [TranscriptSegment]) -> Bool {
        guard clips.count == 2, zip(clips, windows).allSatisfy({ clip, window in
            abs(clip.start - window.start) < 0.002 && abs(clip.end - window.end) < 0.002 &&
            SequenceRecovery.clean(clip.text).hasPrefix(prefix + anchor)
        }), var line = segments.first, let word = line.words.first,
              SequenceRecovery.clean(line.text).hasPrefix(anchor),
              line.words.map(\.text).joined() == line.text,
              abs(word.start - start) < 0.05, word.end > end else { return false }
        line.words[0].start = end
        line.words.insert(TimedWord(text: prefix, start: start, end: end), at: 0)
        line.text = prefix + line.text
        line.start = start
        segments[0] = line
        return true
    }
}
