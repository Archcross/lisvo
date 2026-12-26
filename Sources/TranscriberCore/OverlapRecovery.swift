import Foundation

/// The separator's channels are unordered. Only restore the first voice's
/// missing ending if both voices match adjacent text in the existing transcript.
enum OverlapRecovery {
    struct Track: Decodable {
        let a, b: Double
        let text, trim: String
        var enhanced, confirmation: String?
    }

    struct Window: Decodable {
        let left, right: Double
        let tracks: [Track]
        var total: Int? = nil
        var probability: Double?
    }

    private struct Letter {
        let char: Character
        let time: Double
        let segment, word: Int
    }

    private struct Patch: Hashable {
        let segment, word: Int
        let text: String
    }

    private static func letters(_ s: String) -> [Character] {
        Array(s.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    // Keep a contiguous run heard both with and without the surrounding audio.
    private static func confirmed(_ track: Track) -> [Character] {
        let a = letters(TextCleanup.toTraditional(track.trim))
        let b = letters(TextCleanup.toTraditional(track.text))
        guard a.count <= 160, b.count <= 160 else { return [] }
        var best: [Character] = []
        var lengths = [Int](repeating: 0, count: b.count + 1)
        for i in a.indices {
            for j in b.indices.reversed() {
                let n = a[i] == b[j] ? lengths[j] + 1 : 0
                lengths[j + 1] = n
                if n > best.count { best = Array(a[(i + 1 - n)...i]) }
            }
        }
        return best
    }

    private static func patch(_ window: Window, near words: [Letter]) -> Patch? {
        let voices = window.tracks.sorted { $0.a < $1.a }
        guard voices.count == 2, voices[1].a - voices[0].a >= 0.1,
              min(voices[0].b, voices[1].b, window.right) - max(voices[1].a, window.left) >= 0.1,
              words.count >= 6 else { return nil }
        let first = confirmed(voices[0]), second = confirmed(voices[1])
        guard first.count >= 5, second.count >= 3,
              !String(first).contains(String(second)), !String(second).contains(String(first)) else { return nil }
        let context = String(words.map(\.char))
        var candidates: [Patch: Int] = [:]
        for k in 3...(words.count - 3) {
            let previous = words[k - 1], next = words[k]
            guard next.time > window.left - 0.7, next.time < window.right + 0.7,
                  previous.segment != next.segment || previous.word != next.word else { continue }
            var right = 0
            while right < min(second.count, words.count - k), second[right] == words[k + right].char { right += 1 }
            guard right >= 3 else { continue }
            for cut in max(3, first.count - 8)...(first.count - 2) {
                var left = 0
                while left < min(cut, k), first[cut - 1 - left] == words[k - 1 - left].char { left += 1 }
                guard left >= 3 else { continue }
                let extra = String(first[cut...])
                guard extra.allSatisfy({ $0.unicodeScalars.allSatisfy { $0.properties.isIdeographic } }), !context.contains(extra),
                      !String(words[k...].prefix(5).map(\.char)).contains(extra.prefix(2)),
                      !String(words[..<k].suffix(5).map(\.char)).contains(extra.suffix(2)) else { continue }
                let patch = Patch(segment: previous.segment, word: previous.word, text: extra)
                candidates[patch] = max(candidates[patch] ?? 0, left + right)
            }
        }
        guard let score = candidates.values.max() else { return nil }
        let best = candidates.filter { $0.value == score }
        return best.count == 1 ? best.first?.key : nil
    }

    /// Keep word, segment and speaker timing intact. A recovered ending shares
    /// the preceding word's timestamp. Never overwrite text or infer speaker IDs.
    static func merge(_ windows: [Window], into segments: inout [TranscriptSegment]) -> Int {
        var lettersByTime: [Letter] = []
        for (i, segment) in segments.enumerated() {
            for (j, word) in segment.words.enumerated() {
                let mid = (word.start + word.end) / 2
                for char in letters(word.text) {
                    lettersByTime.append(Letter(char: char, time: mid, segment: i, word: j))
                }
            }
        }
        var count = 0
        var lastEnd = -Double.infinity
        var cursor = 0
        for window in windows.sorted(by: { $0.left < $1.left }) where window.tracks.count == 2 {
            guard window.left > lastEnd else { continue }
            while cursor < lettersByTime.count && lettersByTime[cursor].time < window.left - 4 { cursor += 1 }
            let nearby = lettersByTime[cursor...].prefix { $0.time <= window.right + 4 }
            guard let change = patch(window, near: Array(nearby)) else { continue }
            var segment = segments[change.segment]
            guard segment.words.map(\.text).joined() == segment.text else { continue }
            var text = segment.words[change.word].text
            guard let end = text.lastIndex(where: { $0.isLetter || $0.isNumber }) else { continue }
            let index = text.index(after: end)
            let punctuation = index == text.endIndex && change.word + 1 < segment.words.count ? "，" : ""
            text.insert(contentsOf: change.text + punctuation, at: index)
            segment.words[change.word].text = text
            segment.text = segment.words.map(\.text).joined()
            segments[change.segment] = segment
            count += 1
            lastEnd = window.right
        }
        return count
    }
}
