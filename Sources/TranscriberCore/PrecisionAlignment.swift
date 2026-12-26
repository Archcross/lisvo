import Foundation

/// 兩個辨識器的斷句不同。用 Apple 片語時間分到對應的 Qwen 音訊區間，
/// 再以兩邊相同的字定位差異。標點與空格不參與比對，也不會被蘋果的排版覆蓋。
struct PrecisionAlignment {
    struct Alternative: Equatable {
        let range: Range<Int>
        let replacement: String
    }

    let text: [Character]
    let alternatives: [Alternative]
    let contextGaps: [PrecisionReview.Difference]
    let differences: [PrecisionReview.Difference]
    let candidates: [PrecisionReview.Candidate]
    let spoken: [SpokenReview]
    private let boundaries: [Double]
    private let ends: [Int: Double]

    func time(at index: Int) -> Double { boundaries[index] }

    static func words(from segments: [TranscriptSegment]) -> [TimedWord] {
        segments.flatMap { segment -> [TimedWord] in
            if !segment.words.isEmpty { return segment.words }
            return [TimedWord(text: segment.text, start: segment.start, end: segment.end)]
        }.filter { $0.start.isFinite && $0.end.isFinite && $0.end >= $0.start }
            .sorted { ($0.start + $0.end) < ($1.start + $1.end) }
    }

    static func partition(_ words: [TimedWord], by chunks: [QwenWorker.Chunk]) -> [[TimedWord]] {
        var lists = Array(repeating: [TimedWord](), count: chunks.count)
        var index = 0
        for word in words {
            let mid = (word.start + word.end) / 2
            while index < chunks.count && mid >= chunks[index].end { index += 1 }
            if index < chunks.count && mid >= chunks[index].start { lists[index].append(word) }
        }
        return lists
    }

    init(chunk: QwenWorker.Chunk, apple: [TimedWord]) {
        let chars = Array(chunk.text)
        text = chars
        let q = chars.indices.filter { chars[$0].isLetter || chars[$0].isNumber }
        var other: [Character] = []
        var times: [Double] = [], stops: [Double] = []
        for word in apple {
            let letters = word.text.filter { $0.isLetter || $0.isNumber }
            for (i, letter) in letters.enumerated() {
                other.append(letter)
                let step = (word.end - word.start) / Double(letters.count)
                times.append(word.start + step * Double(i))
                stops.append(word.start + step * Double(i+1))
            }
        }
        var inserted = Set<Int>(), removed = Set<Int>()
        // 限制異常重複輸出的比對開銷。
        if !q.isEmpty, !other.isEmpty, max(q.count, other.count) <= 600 {
            for change in other.difference(from: q.map { chars[$0] }) {
                switch change {
                case .remove(let i, _, _): removed.insert(i)
                case .insert(let j, _, _): inserted.insert(j)
                }
            }
        } else {
            removed = Set(q.indices)
        }
        let matches = Array(zip(q.indices.filter { !removed.contains($0) },
                                other.indices.filter { !inserted.contains($0) }))
        var patches: [Alternative] = []
        var shortEdits: [SpokenReview] = []
        var localGaps = [PrecisionReview.Difference]()
        var gaps: [PrecisionReview.Difference] = []
        var options: [PrecisionReview.Candidate] = []
        var edges = Array(repeating: chunk.start, count: chars.count + 1)
        var limits: [Int: Double] = [:]
        var last = 0
        func anchor(_ index: Int, at time: Double) {
            guard index > last else { return }
            let next = min(chunk.end, max(edges[last], time))
            let step = (next - edges[last]) / Double(index - last)
            for offset in (last + 1)...index {
                edges[offset] = edges[last] + Double(offset - last) * step
            }
            last = index
        }
        if matches.count >= 3, matches.count * 2 >= max(q.count, other.count) {
            if let first = times.first, let match = matches.first, match.0 <= match.1 {
                edges[0] = min(chunk.end, max(chunk.start, first))
            }
            for (i, j) in matches {
                anchor(q[i], at: times[j])
                limits[q[i]] = min(chunk.end, stops[j])
            }
            // 密集差異有時只隔一個相同字。這類詞另取證據，不放寬原本的 AI 選詞條件。
            for k in matches.indices where k >= 2 && k + 1 < matches.count {
                let (l, a) = matches[k - 1], (r, b) = matches[k]
                let strongLeft = matches[k-2] == (l-1, a-1)
                let strongRight = matches[k+1] == (r+1, b+1)
                let strong = strongLeft && strongRight
                if strong, r - l <= 2, (2...3).contains(b - a),
                   let edit = SpokenReview(text: chars, before: q[l], after: q[r],
                       replacement: String(other[(a+1)..<b]), onset: times[a+1], end: stops[b-1],
                       previousEnd: stops[a], nextStart: times[b]) {
                    shortEdits.append(edit)
                }
                guard strongLeft || strongRight, (2...7).contains(r-l), b-a == r-l else { continue }
                let center = (times[a+1] + stops[b-1]) / 2
                let diff = q[l+1]..<(q[r-1]+1)
                let appleTerm = String(other[(a+1)..<b])
                if diff.count == r-l-1 {
                    let gap = PrecisionReview.Difference(span: diff, apple: appleTerm, center: center)
                    if diff.count <= 2 { localGaps.append(gap) }
                    if strong && (2...3).contains(diff.count) { gaps.append(gap) }
                    if let option = gap.contextual(in: chars),
                       options.last.map({ $0.span.upperBound <= diff.lowerBound }) ?? true {
                        options.append(option)
                    }
                }
                guard strong || r-l == 2 else { continue }
                // 單字差異必須能和左右組成一個詞，且原組合在字庫中不存在。
                let spans = r-l == 2 ? [(l, r-1), (l+1, r), (l, r)] : [(l+1, r-1)]
                for (start, end) in spans {
                    let range = q[start]..<(q[end]+1)
                    guard range.count == end-start+1 else { continue }
                    let original = String(chars[range])
                    let known = r-l == 2 && ChineseLexicon.shared?.score(of: original) != nil
                    let replacement = String(other[(a+start-l)...(a+end-l)])
                    let splitWord = r-l == 2 && Self.splitsWord(chars, at: q[l+1], within: range)
                    if !splitWord, let option = PrecisionReview.Candidate(text: chars, range: range, replacement: replacement, time: center, rule: known ? .recurring : .phonetic),
                       options.last.map({ $0.span.upperBound <= range.lowerBound }) ?? true,
                       r-l > 2 || option.close || (!known && option.dictionaryWord) {
                        options.append(option)
                    }
                    if strong && !known && !splitWord && Self.allowed(original, replacement) {
                        patches.append(Alternative(range: range, replacement: replacement))
                        break
                    }
                }
            }
        }
        anchor(chars.count, at: chunk.end)
        spoken = shortEdits
        boundaries = edges
        ends = limits
        alternatives = patches
        candidates = options
        contextGaps = localGaps
        differences = gaps
    }

    // 單字換掉後不能拆開原來的詞。例如「人資處」不能取後兩字換成「之處」。
    private static func splitsWord(_ text: [Character], at i: Int, within span: Range<Int>) -> Bool {
        guard let lexicon = ChineseLexicon.shared else { return true }
        for size in 2...4 where size <= text.count {
            for start in max(0, i-size+1)...min(i, text.count-size) {
                let range = start..<(start+size)
                if range != span && lexicon.score(of: String(text[range])) != nil { return true }
            }
        }
        return false
    }

    /// 限讀音相近的等長中文詞。數量、否定詞、英文和跨句的差異不自動改。
    static func safePair(_ lhs: String, _ rhs: String) -> Bool {
        lhs != rhs && lhs.count == rhs.count && (2...6).contains(lhs.count) &&
            unprotected(lhs) && unprotected(rhs)
    }

    static func unprotected(_ term: String) -> Bool {
        let protected = "不沒無非別未否勿零〇一二三四五六七八九十百千萬億兩半幾多少上下前後是有能可要"
        return term.allSatisfy({ $0 >= "一" && $0 <= "鿿" && !protected.contains($0) })
    }

    static func allowed(_ lhs: String, _ rhs: String) -> Bool {
        ChineseLexicon.shared?.score(of: rhs) != nil && VerbatimGuard.permits(lhs, rhs)
    }

    /// 模型只能從兩個含上下文的句子選擇，交換順序仍選 Apple 才套用。
    func reviewed(using chooser: any SentenceChooser, before: String, after: String) async throws -> String {
        var output = text
        for item in alternatives {
            try Task.checkCancellation()
            let source = String(text[item.range])
            guard output[item.range].elementsEqual(source),
                  VerbatimGuard.permits(source, item.replacement) else { continue }
            let prefix = (String(before.suffix(40)) + String(text[..<item.range.lowerBound])).suffix(40)
            let suffix = (String(text[item.range.upperBound...]) + String(after.prefix(40))).prefix(40)
            let original = String(prefix) + String(text[item.range]) + suffix
            let candidate = String(prefix) + item.replacement + suffix
            guard try await chooser.chooseSentence(from: [original, candidate]) == 1 else { continue }
            try Task.checkCancellation()
            if try await chooser.chooseSentence(from: [candidate, original]) == 0 {
                guard VerbatimGuard.permits(String(output[item.range]), item.replacement) else { continue }
                output.replaceSubrange(item.range, with: item.replacement)
            }
        }
        return String(output)
    }

    /// 保留 Qwen 的標點，字間時間以兩側對齊點內插，供分講者和回聽使用。
    func segments(_ reviewed: String, edits: [Int: SpokenReview] = [:]) -> [TranscriptSegment] {
        let chars = reviewed.count == text.count ? Array(reviewed) : text
        var output: [TranscriptSegment] = []
        var words: [TimedWord] = []
        // 句尾標點跟前一個字共用時間，避免停頓時把標點切給另一名講者。
        let letters = chars.indices.filter { chars[$0].isLetter || chars[$0].isNumber }
        for (n, i) in letters.enumerated() {
            let start = n == 0 ? 0 : i
            let end = n+1 == letters.count ? chars.count : letters[n+1]
            var piece = String(chars[start..<end])
            if let edit = edits[i] {
                // Retain punctuation, speaker alignment and timing. Inserted words
                // share the following word's interval instead of shifting the rest.
                piece = String(chars[start..<i]) + edit.replacement + String(chars[(i + edit.original.count)..<end])
            }
            let stop = min(boundaries[end], ends[i] ?? boundaries[end])
            let finish = stop > boundaries[start] ? stop : boundaries[end]
            words.append(TimedWord(text: piece, start: boundaries[start], end: finish))
            if end == chars.count || piece.contains(where: { "。！？!?".contains($0) }) ||
                (piece.contains(where: { "，；、".contains($0) }) && finish - words[0].start > 5) {
                let line = words.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                if !line.isEmpty {
                    output.append(TranscriptSegment(start: words[0].start, end: finish, text: line, words: words))
                }
                words = []
            }
        }
        return output
    }
}
