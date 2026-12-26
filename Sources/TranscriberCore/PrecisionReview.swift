import Foundation

/// 僅用本次錄音。先凍結第一輪用詞次數，不把後來的修正當成下一處的依據。
struct PrecisionReview {
    struct Difference {
        let span: Range<Int>
        let apple: String
        let center: Double

        // 連接詞和助動詞可能整個聽錯。只交給局部音訊驗證，不按全文詞頻替換。
        func contextual(in text: [Character]) -> Candidate? {
            let source = String(text[span])
            let links: Set<String> = ["如果", "因為", "所以", "而且", "雖然", "其實", "應該", "可能", "然後", "或者"]
            let auxiliary = ["我", "你", "他"].contains(source) && ["會", "想", "敢"].contains(apple)
            guard auxiliary || (links.contains(source) && links.contains(apple)),
                  span.lowerBound >= 2, span.upperBound + 2 <= text.count else { return nil }
            return Candidate(text: text, range: span, replacement: apple, time: center, rule: .context)
        }
    }

    enum Rule { case phonetic, recurring, context, recording }

    struct Candidate {
        let span: Range<Int>
        let original: String
        let other: String
        let center: Double
        let left: String
        let right: String
        let close: Bool
        let rule: Rule
        let dictionaryWord: Bool

        init?(text: [Character], range: Range<Int>, replacement: String, time: Double, rule: Rule = .phonetic) {
            let source = String(text[range])
            guard let lexicon = ChineseLexicon.shared else { return nil }
            guard source != replacement, source.count == replacement.count else { return nil }
            if rule != .context && !PrecisionAlignment.safePair(source, replacement) { return nil }
            self.rule = rule
            let a = ChineseHomophoneCandidates.readings(of: Array(source), lexicon: lexicon).readings
            let b = ChineseHomophoneCandidates.readings(of: Array(replacement), lexicon: lexicon).readings
            let sounds = zip(a, b).map { Self.distance($0, $1) }
            guard rule == .context || rule == .recording || !sounds.contains(2) else { return nil }
            // 漢字形體差異交由現有的字形校正處理。
            guard source.applyingTransform(.init("Hant-Hans"), reverse: false) !=
                    replacement.applyingTransform(.init("Hant-Hans"), reverse: false) else { return nil }
            let prefix = text[..<range.lowerBound].filter { $0.isLetter || $0.isNumber }
            let suffix = text[range.upperBound...].filter { $0.isLetter || $0.isNumber }
            left = String(prefix.suffix(2))
            right = String(suffix.prefix(2))
            guard left.count == 2 || right.count == 2 else { return nil }
            // 不根據同音猜人名或稱謂前的姓氏。
            guard !["叫", "姓", "那個", "我是", "這位"].contains(where: { prefix.suffix($0.count).elementsEqual($0) }),
                  !["先生", "小姐", "老師", "同學", "經理", "主任"].contains(right) else { return nil }
            span = range
            original = source
            other = replacement
            center = time
            dictionaryWord = lexicon.score(of: replacement) != nil
            close = !sounds.contains(1) && dictionaryWord
        }

        /// 0 同音或鼻音韻尾相近，1 聲母相近但須有重聽支持，2 不適合自動替換。
        static func distance(_ a: String, _ b: String) -> Int {
            let lhs = Array(a.filter { !"ˊˇˋ˙".contains($0) })
            let rhs = Array(b.filter { !"ˊˇˋ˙".contains($0) })
            guard !lhs.isEmpty, lhs.count == rhs.count else { return 2 }
            if lhs == rhs { return 0 }
            if lhs.dropLast() == rhs.dropLast(),
               let l = lhs.last, let r = rhs.last, "ㄢㄣㄤㄥ".contains(l), "ㄢㄣㄤㄥ".contains(r) { return 0 }
            if lhs.dropFirst() == rhs.dropFirst(), let l = lhs.first, let r = rhs.first,
               ["ㄓㄔㄕㄗㄘㄙ", "ㄈㄏ", "ㄋㄌ"].contains(where: { $0.contains(l) && $0.contains(r) }) { return 1 }
            return 2
        }

        func supported(by transcript: String) -> Bool {
            let line = transcript.filter { $0.isLetter || $0.isNumber }
            func anchored(_ term: String) -> Bool {
                (left.count == 2 && line.contains(left + term)) ||
                (right.count == 2 && line.contains(term + right))
            }
            if rule == .context {
                return left.count == 2 && right.count == 2 && line.contains(left + other + right) && !anchored(original)
            }
            return anchored(other) && !anchored(original)
        }
    }

    struct Request {
        let index: Int
        let candidate: Candidate
    }

    let repeated: [Request]
    let requests: [Request]

    init(alignments: [PrecisionAlignment]) {
        let options = alignments.enumerated().flatMap { i, alignment in
            alignment.candidates.map { Request(index: i, candidate: $0) }
        }
        let wanted = Set(options.flatMap { [$0.candidate.original, $0.candidate.other] })
        let gaps = alignments.flatMap(\.differences)
        let indexedLengths = Set(gaps.map { $0.span.count })
        let lengths = Set(wanted.map(\.count)).union(indexedLengths)
        var counts: [String: Int] = [:]
        var local: [Int: [String: Int]] = [:]
        for (i, a) in alignments.enumerated() {
            for length in lengths where length <= a.text.count {
                for offset in 0...(a.text.count - length) {
                    let term = String(a.text[offset..<(offset + length)])
                    if wanted.contains(term) || (indexedLengths.contains(length) && term.allSatisfy({ $0 >= "一" && $0 <= "鿿" })) {
                        counts[term, default: 0] += 1
                        local[i, default: [:]][term, default: 0] += 1
                    }
                }
            }
        }
        var matches: [Request] = [], pending: [Request] = []
        let byChunk = Dictionary(grouping: options, by: \.index)
        for option in options {
            let c = option.candidate
            // 同一處重複說兩次不算別段佐證。原詞本身反覆出現時保留。
            let elsewhere = counts[c.other, default: 0] - (local[option.index]?[c.other] ?? 0)
            if c.rule == .context {
                pending.append(option)
                continue
            }
            if c.rule == .recurring {
                // 兩者都是詞時，要求同段重複分歧、別段多次支持，排除只看字頻的二選一。
                let n = counts[c.original, default: 0]
                if c.close, n >= 2, n == local[option.index]?[c.original], elsewhere >= 2 * n,
                   byChunk[option.index]?.contains(where: { $0.candidate.span != c.span &&
                       $0.candidate.original == c.original && $0.candidate.other == c.other }) == true {
                    matches.append(option)
                }
                continue
            }
            guard counts[c.original] == 1 else { continue }
            if c.close && elsewhere >= 2 {
                matches.append(option)
            } else {
                pending.append(option)
            }
        }
        if !gaps.isEmpty, let lexicon = ChineseLexicon.shared {
            let index = RecordingTerms(counts: counts, lexicon: lexicon)
            for (i, alignment) in alignments.enumerated() {
                for gap in alignment.differences {
                    guard !matches.contains(where: { $0.index == i && $0.candidate.span.overlaps(gap.span) }),
                          let c = index.resolve(gap, in: alignment.text, local: local[i] ?? [:]) else { continue }
                    pending.removeAll { $0.index == i && $0.candidate.span.overlaps(gap.span) }
                    matches.append(Request(index: i, candidate: c))
                }
            }
        }
        repeated = matches
        requests = pending
    }

    func corrections(replays: [QwenWorker.Chunk]) -> [Int: [Candidate]] {
        var result: [Int: [Candidate]] = [:]
        for entry in repeated { result[entry.index, default: []].append(entry.candidate) }
        if replays.count == requests.count {
            for (entry, clip) in zip(requests, replays) where entry.candidate.supported(by: clip.text) {
                result[entry.index, default: []].append(entry.candidate)
            }
        }
        return result
    }
}

/// Apple 的近音寫法不成詞時，查同一份錄音中獨立出現的詞。讀音鍵只合併聲調與捲舌差異。
private struct RecordingTerms {
    let counts: [String: Int]
    let lexicon: ChineseLexicon
    private var terms: [[String]: [String]] = [:]

    init(counts: [String: Int], lexicon: ChineseLexicon) {
        self.counts = counts
        self.lexicon = lexicon
        for (term, count) in counts where count >= 3 && (2...3).contains(term.count) {
            guard lexicon.score(of: term) != nil || (term.count == 3 && count >= 5),
                  let key = sounds(term) else { continue }
            terms[key, default: []].append(term)
        }
    }

    private func sounds(_ word: String) -> [String]? {
        let readings = ChineseHomophoneCandidates.readings(of: Array(word), lexicon: lexicon).readings
        guard readings.count == word.count, !readings.contains("") else { return nil }
        return readings.map { reading in
            reading.filter { !"ˊˇˋ˙".contains($0) }
                .replacingOccurrences(of: "ㄓ", with: "ㄗ")
                .replacingOccurrences(of: "ㄔ", with: "ㄘ")
                .replacingOccurrences(of: "ㄕ", with: "ㄙ")
        }
    }

    func resolve(_ gap: PrecisionReview.Difference, in text: [Character],
                 local: [String: Int]) -> PrecisionReview.Candidate? {
        let source = String(text[gap.span])
        guard PrecisionAlignment.safePair(source, gap.apple),
              lexicon.score(of: gap.apple) == nil, counts[source] == local[source],
              let target = sounds(gap.apple), let base = sounds(source),
              let candidates = terms[target], candidates.count == 1, let term = candidates.first,
              term != source, term != gap.apple,
              counts[term, default: 0] - local[term, default: 0] >= 3 else { return nil }
        // 原稿也要有音近證據。兩字詞只額外容許一個鼻音韻尾的差異。
        let differences = zip(base, target).filter { $0 != $1 }
        guard differences.count <= 1 else { return nil }
        if let (a, b) = differences.first {
            if source.count == 2 {
                guard let lastA = a.last, let lastB = b.last, Set([lastA, lastB]) == Set("ㄜㄥ"),
                      a.dropLast() == b.dropLast() else { return nil }
            } else {
                guard term.first == source.first, counts[term, default: 0] - local[term, default: 0] >= 5 else { return nil }
            }
        }
        return PrecisionReview.Candidate(text: text, range: gap.span, replacement: term,
                                         time: gap.center, rule: .recording)
    }
}
