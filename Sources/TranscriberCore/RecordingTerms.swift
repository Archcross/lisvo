import Foundation

/// Reconcile Latin spellings using only the two drafts of this recording.
/// No candidate is inferred from a permanent glossary or a previous job.
struct RecordingTerm {
    typealias Clip = QwenWorker.Chunk
    let chunk: Int
    let original: String
    let spelling: String
    let left: String
    let right: String
    let time: Double
    let windows: [QwenWorker.Window]
    private let partial: Bool

    private static func latin(_ c: Character) -> Bool { c.isASCII && c.isLetter }
    private static func compact(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func plan(_ chunks: [Clip], apple: [[TimedWord]], alignments: [PrecisionAlignment]) -> [Self] {
        guard chunks.count == apple.count, chunks.count == alignments.count,
              let duration = chunks.last?.end else { return [] }
        let second = apple.map { compact($0.map(\.text).joined()) }
        // A transcription may split a spelling across adjacent timed words,
        // or omit a final silent e. Require another occurrence in Apple Speech.
        var forms = [String: Set<String>]()
        var sources = [String: Set<Int>]()
        for (i, chunk) in chunks.enumerated() {
            for word in chunk.text.split(whereSeparator: { !latin($0) }) where (4...20).contains(word.count) {
                let name = String(word), key = name.lowercased()
                forms[key, default: []].insert(name)
                if key.hasSuffix("e") && key.count > 4 { forms[String(key.dropLast()), default: []].insert(name) }
            }
            for word in second[i].split(whereSeparator: { !latin($0) }) where word.count >= 4 {
                sources[String(word), default: []].insert(i)
            }
        }
        var known = [String: String]()
        for (key, positions) in sources where positions.count >= 2 {
            guard let names = forms[key], Set(names.map { $0.lowercased() }).count == 1,
                  let term = names.sorted().first, positions.contains(where: {
                      chunks[$0].text.split(whereSeparator: { !latin($0) }).contains { $0.lowercased() == term.lowercased() }
                  }) else { continue }
            known[key] = term
        }
        guard !known.isEmpty else { return [] }
        var proposals = [Self]()
        for (i, line) in second.enumerated() where line.count <= 600 && chunks[i].text.count <= 600 {
            let text = Array(line), draft = alignments[i].text
            let indices = draft.indices.filter { draft[$0].isLetter || draft[$0].isNumber }
            let reduced = indices.map { draft[$0] }
            guard reduced.count >= 6 else { continue }
            var j = 0
            while j < text.count {
                guard latin(text[j]) else { j += 1; continue }
                let start = j
                while j < text.count && latin(text[j]) { j += 1 }
                let key = String(text[start..<j])
                let partial = key.count == 1
                let options = partial ? Set(known.filter { $0.key.hasPrefix(key) }.values) : Set([known[key]].compactMap { $0 })
                guard options.count == 1, let spelling = options.first, start >= 2 else { continue }
                let left = String(text[start-2..<start])
                for end in (partial ? j+1 : j)...(partial ? j+2 : j) where end+2 <= text.count {
                    let right = String(text[end..<end+2])
                    guard (left + right).allSatisfy({ $0 >= "一" && $0 <= "鿿" }) else { continue }
                    for k in 2..<(reduced.count-3) where reduced[k-2..<k].elementsEqual(left) {
                        for n in 2...4 where k+n+2 <= reduced.count && reduced[k+n..<k+n+2].elementsEqual(right) {
                            let old = String(reduced[k..<k+n])
                            guard PrecisionAlignment.unprotected(old), indices[k+n-1]-indices[k] == n-1,
                                  chunks[i].text.components(separatedBy: old).count == 2 else { continue }
                            let t = alignments[i].time(at: indices[k])
                            guard t >= 5, t + 6 <= duration else { continue }
                            let windows = [QwenWorker.Window(start: t-3, end: t+4, term: spelling),
                                           QwenWorker.Window(start: t-5, end: t+6, term: spelling)]
                            proposals.append(Self(chunk: i, original: old, spelling: spelling, left: left,
                                                  right: right, time: t, windows: windows, partial: partial))
                        }
                    }
                }
            }
        }
        let byWord = Dictionary(grouping: proposals, by: \.original)
        return proposals.filter { item in
            guard let group = byWord[item.original], Set(group.map(\.spelling)).count == 1,
                  group.filter({ $0.chunk == item.chunk }).count == 1 else { return false }
            // A lone Latin initial is insufficient without a second, fully matched use.
            return !item.partial || (item.original.count >= 3 && group.contains { !$0.partial && $0.chunk != item.chunk })
        }
    }

    func apply(_ replies: [Clip], to lines: inout [TranscriptSegment]) -> Bool {
        let expected = left + spelling.lowercased() + right
        guard replies.count == 2, zip(replies, windows).allSatisfy({ clip, window in
            abs(clip.start-window.start) < 0.001 && abs(clip.end-window.end) < 0.001 &&
            Self.compact(clip.text).components(separatedBy: expected).count == 2
        }), Self.compact(lines.map(\.text).joined()).contains(left + original + right) else { return false }
        for i in lines.indices {
            let words = lines[i].words
            guard words.map(\.text).joined() == lines[i].text else { continue }
            for j in words.indices where abs(words[j].start-time) < 0.001 {
                let end = j + original.count
                guard end <= words.count, words[j..<end].map(\.text).joined() == original,
                      words[end-1].end > time, words[end-1].end-time <= 2.5 else { continue }
                let term = TimedWord(text: spelling, start: time, end: words[end-1].end)
                lines[i].words.replaceSubrange(j..<end, with: [term])
                lines[i].text = lines[i].words.map(\.text).joined()
                return true
            }
        }
        return false
    }
}
