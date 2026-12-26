import Foundation

/// The separator has no speaker identities. Insert only independently audible
/// speech next to a matching main voice, never under the main voice's label.
enum InterjectionRecovery {
    private typealias Track = OverlapRecovery.Track
    private typealias Window = OverlapRecovery.Window

    private struct Word {
        let segment, index: Int
        let value: TimedWord
        let text: String
    }

    private struct Edit {
        let before, after: Word
        let text: String
        let start, end: Double
    }

    private static func clean(_ text: String) -> String {
        SequenceRecovery.clean(TextCleanup.toTraditional(text))
    }

    // A second track can start speaking before the first has finished.
    // Require the same leading phrase on two cuts and anchors on both sides.
    private static func leading(_ track: Track, other: Track, left: String, right: String) -> String? {
        let a = clean(track.trim), b = clean(track.enhanced ?? "")
        guard track.a > other.a, left.count >= 3, right.count >= 4,
              clean(other.trim).hasSuffix(left.suffix(3)),
              clean(other.text).contains(left.suffix(3)),
              a == b, let range = a.range(of: String(right.prefix(4))) else { return nil }
        let prefix = String(a[..<range.lowerBound])
        guard (2...5).contains(prefix.count),
              ["因為", "然後", "所以", "其實", "就是", "但是", "如果"].contains(where: prefix.hasPrefix),
              prefix.allSatisfy({ $0 >= "一" && $0 <= "鿿" && !"不無沒非未否零一二三四五六七八九十百千萬億".contains($0) }),
              !left.hasSuffix(prefix), !right.hasPrefix(prefix) else { return nil }
        return prefix
    }

    private static func phrase(_ track: Track, context: String) -> String? {
        let trimmed = clean(track.trim), full = clean(track.text)
        let enhanced = clean(track.enhanced ?? ""), check = clean(track.confirmation ?? "")
        let rawAgreement = full.contains(trimmed) && !trimmed.isEmpty
        let term = rawAgreement ? trimmed : enhanced
        guard (3...8).contains(term.count), !context.contains(term),
              (0.25...1.7).contains(track.b - track.a),
              track.b - track.a >= Double(term.count) * 0.085 else { return nil }
        if !rawAgreement {
            guard enhanced == check else { return nil }
        } else if !enhanced.isEmpty && enhanced != term { return nil }
        if term == "okok" {
            return !context.contains("ok") && full.contains(term) ? "OKOK" : nil
        }
        if term == "嗯嗯嗯" {
            return rawAgreement && full == term && !context.contains("嗯") ? term : nil
        }
        guard term.allSatisfy({ $0 >= "一" && $0 <= "鿿" }),
              Set(term).count >= 3,
              !term.contains(where: { "零〇二三四五六七八九十百千萬億兩".contains($0) }),
              !term.contains("一") || term.hasPrefix("第一") && term.count >= 4,
              !term.contains(where: { "不無沒非未否".contains($0) }) || rawAgreement && check == term,
              !context.contains(term.prefix(2)), !context.contains(term.suffix(2))
        else { return nil }
        return term
    }

    private static func locate(_ window: Window, words: [Word]) -> Edit? {
        guard window.tracks.count == 2, let probability = window.probability, probability >= 0.55,
              words.count >= 5 else { return nil }
        let context = words.map(\.text).joined()
        var choices: [Edit] = []
        for (voice, main) in [(window.tracks[0],window.tracks[1]),(window.tracks[1],window.tracks[0])] {
            guard min(voice.b, main.b, window.right) - max(voice.a, main.a, window.left) >= 0.1 else { continue }
            let term = phrase(voice, context: context)
            let mainText = clean(main.text), mainTrim = clean(main.trim)
            for i in 1..<words.count {
                let prev = words[i-1], next = words[i]
                let cut = next.value.start
                guard cut >= window.left - 1.0, prev.value.end <= window.right + 0.25,
                      prev.value.end <= cut + 0.001 else { continue }
                let left = words[..<i].map(\.text).joined()
                let right = words[i...].map(\.text).joined()
                let match = leading(voice, other: main, left: left, right: right)
                if match == nil {
                    guard let term, !mainText.contains(term.lowercased()),
                          !left.hasSuffix(term.suffix(1)), !right.hasPrefix(term.prefix(1)) else { continue }
                    if term.count == 3 && term != "嗯嗯嗯" {
                        let connector = ["所以", "然後", "因為", "但是"].contains(where: term.hasPrefix)
                        let length = connector && prev.segment != next.segment ? 1 : 2
                        guard left.count >= length, clean(voice.text).contains(String(left.suffix(length)) + term) else { continue }
                    }
                    let anchors = [String(left.suffix(4)), String(right.prefix(4)),
                                   String(left.suffix(2)) + String(right.prefix(2))]
                    guard anchors.contains(where: { $0.count == 4 && mainText.contains($0) && mainTrim.contains($0) })
                    else { continue }
                }
                guard let text = match ?? term else { continue }
                // Use real silence or the part of a stretched alignment covered
                // by the second voice. Reserve the adjacent syllables.
                let a = prev.value.end, b = next.value.start
                let start: Double, end: Double
                if b-a >= 0.2 && abs(a-voice.b) <= 0.15 {
                    // A gap after a complete phrase cannot be used as evidence
                    // for a voice that has already ended.
                    continue
                } else if abs(b-voice.b) < 0.13 && prev.value.end-prev.value.start >= 0.32 &&
                            prev.segment != next.segment && voice.a < b-0.18 {
                    start = max(voice.a, prev.value.start + 0.12)
                    end = min(b, voice.b)
                } else if next.value.end-b >= 0.42 && voice.a >= b-0.65 &&
                          voice.a <= next.value.end-0.12 && voice.b >= b+0.12 && (match != nil || voice.b <= next.value.end + 0.2) {
                    start = max(b, voice.a)
                    end = min(voice.b, next.value.end-0.12)
                } else if b-a >= 0.2 {
                    start = max(a, voice.a)
                    end = min(b, voice.b)
                } else { continue }
                guard end-start >= 0.16 else { continue }
                choices.append(Edit(before: prev, after: next, text: text, start: start, end: end))
            }
        }
        return choices.count == 1 ? choices[0] : nil
    }

    static func merge(_ windows: [OverlapRecovery.Window], into segments: inout [TranscriptSegment]) -> Int {
        var count = 0
        var lastStart = Double.infinity
        for window in windows.sorted(by: { $0.left > $1.left }) where window.right < lastStart {
            var local: [Word] = []
            for (i, line) in segments.enumerated() where line.end >= window.left-4 && line.start <= window.right+4 {
                guard line.words.map(\.text).joined() == line.text else { local.removeAll(); break }
                for (j, word) in line.words.enumerated() where word.end >= window.left-4 && word.start <= window.right+4 {
                    let text = SequenceRecovery.clean(word.text)
                    if !text.isEmpty { local.append(Word(segment: i, index: j, value: word, text: text)) }
                }
            }
            guard let edit = locate(window, words: local) else { continue }
            let l = edit.before, r = edit.after
            guard r.segment <= l.segment+1, l.index+1 == (l.segment == r.segment ? r.index : segments[l.segment].words.count),
                  l.segment == r.segment || r.index == 0 else { continue }
            var prior = segments[l.segment], next = segments[r.segment]
            prior.words = Array(prior.words[...l.index])
            next.words = Array(next.words[r.index...])
            if l.segment == r.segment { next.id = UUID() }
            prior.end = min(prior.end, l.value.end, edit.start)
            prior.words[l.index].end = prior.end
            next.start = max(next.start, r.value.start, edit.end)
            next.words[0].start = next.start
            guard prior.end > l.value.start, next.start < r.value.end else { continue }
            prior.text = prior.words.map(\.text).joined()
            next.text = next.words.map(\.text).joined()
            let word = TimedWord(text: edit.text, start: edit.start, end: edit.end)
            let added = TranscriptSegment(start: edit.start, end: edit.end, text: edit.text, words: [word])
            segments.replaceSubrange(l.segment...r.segment, with: [prior, added, next])
            count += 1
            lastStart = window.left
        }
        return count
    }
}
