import Foundation

/// 精確模式專用的輕量標點與斷句優化。
///
/// 以「同一位講者連續發言」為單位，結合 CT-Transformer 標點機率與字詞時間停頓，
/// 只補強缺失標點、將過長句中適當逗號升級為句號／問號、補齊段尾標點，並依句末標點重新分段。
/// 嚴格鎖定字母與數字骨架（skeleton）完全不變，絕不增刪或改動任何一字。
enum PrecisionPunctuation {
    struct Unit: Equatable {
        let text: String
        let query: String
        let leading: String
        let trailing: String
        let originalPunct: Character?
        let start: Double
        let end: Double
    }

    struct Result {
        var segments: [TranscriptSegment]
        var inserted: Int
        var upgraded: Int
    }

    private static let breakMarks: Set<Character> = Set("，。？！、：；…—～,.?!:;")
    private static let sentenceEndMarks: Set<Character> = Set("。？！?!")
    private static let punctuationChoices: [Character] = ["，", "。", "？", "、"]

    /// 這些詞開頭前不應將逗號升級為句號，避免拆斷「因為…，所以…」「雖然…，但是…」等複句。
    private static let noPeriodBeforePrefixes: [String] = [
        "所以", "但是", "不過", "可是", "而且", "並且", "以及", "或者", "或是", "因此", "然後", "然而", "否則", "不然",
        "就", "才", "卻", "跟", "和", "與",
    ]

    /// 這些字前不應插入新逗號或頓號，避免切斷語尾助詞或並列連接詞。
    private static let noInsertBeforeChars: Set<Character> = Set("跟和與的了著過嗎呢吧啊喔哦啦嘛呀欸耶")

    static func run(
        _ segments: [TranscriptSegment],
        predictor: any PunctuationPredictor = PunctuationWorker(),
        status: @Sendable (String) -> Void = { _ in }
    ) async throws -> Result {
        guard !segments.isEmpty else { return Result(segments: segments, inserted: 0, upgraded: 0) }
        let groups = groupBySpeaker(segments)
        let parsed = groups.map { extractUnits(from: $0) }
        let queryTurns = parsed.map { $0.map(\.query) }
        let nonEmptyIndices = queryTurns.indices.filter { !queryTurns[$0].isEmpty }
        guard !nonEmptyIndices.isEmpty else { return Result(segments: segments, inserted: 0, upgraded: 0) }

        let predicted = try await predictor.predict(nonEmptyIndices.map { queryTurns[$0] }, status: status)
        guard predicted.count == nonEmptyIndices.count else { throw PunctuationError.inference }

        var probsByGroup = Array(repeating: [[Double]](), count: groups.count)
        for (offset, groupIndex) in nonEmptyIndices.enumerated() {
            probsByGroup[groupIndex] = predicted[offset]
        }

        var output: [TranscriptSegment] = []
        var totalInserted = 0
        var totalUpgraded = 0
        for (index, group) in groups.enumerated() {
            let units = parsed[index]
            let probs = probsByGroup[index]
            guard !units.isEmpty, probs.count == units.count else {
                output.append(contentsOf: group)
                continue
            }
            let (chosen, inserted, upgraded) = decidePunctuation(units: units, probs: probs)
            let rebuilt = rebuildSegments(
                units: units,
                punctuation: chosen,
                speaker: group.first?.speaker,
                minStart: output.last?.end ?? 0
            )
            // 強制字元骨架不變量守衛：任何異常一律保留原段落，絕不改字。
            if skeleton(of: group) == skeleton(of: rebuilt), !rebuilt.isEmpty {
                output.append(contentsOf: rebuilt)
                totalInserted += inserted
                totalUpgraded += upgraded
            } else {
                output.append(contentsOf: group)
            }
        }
        return Result(segments: output, inserted: totalInserted, upgraded: totalUpgraded)
    }

    static func skeleton(of segments: [TranscriptSegment]) -> String {
        String(segments.flatMap(\.text).filter { $0.isLetter || $0.isNumber })
    }

    static func groupBySpeaker(_ segments: [TranscriptSegment]) -> [[TranscriptSegment]] {
        var groups: [[TranscriptSegment]] = []
        for segment in segments {
            if let last = groups.indices.last, groups[last].first?.speaker == segment.speaker {
                groups[last].append(segment)
            } else {
                groups.append([segment])
            }
        }
        return groups
    }

    /// 將同講者連續段落的字詞拆成可查表的單元序列，完整保留每個字元、英文詞空白與時間戳。
    static func extractUnits(from segments: [TranscriptSegment]) -> [Unit] {
        let words: [TimedWord] = segments.flatMap { segment -> [TimedWord] in
            if !segment.words.isEmpty, segment.words.map(\.text).joined() == segment.text {
                return segment.words
            }
            return [TimedWord(text: segment.text, start: segment.start, end: segment.end)]
        }

        var units: [Unit] = []
        var pendingLeading = ""

        for word in words where !word.text.isEmpty {
            let chars = Array(word.text)
            let totalCount = chars.count
            let duration = max(0, word.end - word.start)
            let step = duration / Double(totalCount)

            var i = 0
            while i < totalCount {
                let ch = chars[i]
                if breakMarks.contains(ch) {
                    if let lastIndex = units.indices.last {
                        let u = units[lastIndex]
                        units[lastIndex] = Unit(
                            text: u.text, query: u.query, leading: u.leading, trailing: u.trailing,
                            originalPunct: ch, start: u.start, end: u.end
                        )
                    } else {
                        pendingLeading.append(ch)
                    }
                    i += 1
                } else if ch.isASCII && (ch.isLetter || ch.isNumber) {
                    var j = i
                    while j < totalCount, chars[j].isASCII && (chars[j].isLetter || chars[j].isNumber) {
                        j += 1
                    }
                    let token = String(chars[i..<j])
                    let start = word.start + step * Double(i)
                    let end = word.start + step * Double(j)
                    units.append(Unit(
                        text: token,
                        query: token.lowercased(),
                        leading: pendingLeading,
                        trailing: "",
                        originalPunct: nil,
                        start: start,
                        end: max(start, end)
                    ))
                    pendingLeading = ""
                    i = j
                } else if ch.isLetter || ch.isNumber {
                    let token = String(ch)
                    let start = word.start + step * Double(i)
                    let end = word.start + step * Double(i + 1)
                    units.append(Unit(
                        text: token,
                        query: toSimplifiedSingleChar(token),
                        leading: pendingLeading,
                        trailing: "",
                        originalPunct: nil,
                        start: start,
                        end: max(start, end)
                    ))
                    pendingLeading = ""
                    i += 1
                } else {
                    // 空白、引號、括號等非斷句字元：歸到前一個單元的 trailing，保留原文排版。
                    if let lastIndex = units.indices.last {
                        let u = units[lastIndex]
                        units[lastIndex] = Unit(
                            text: u.text, query: u.query, leading: u.leading, trailing: u.trailing + String(ch),
                            originalPunct: u.originalPunct, start: u.start, end: u.end
                        )
                    } else {
                        pendingLeading.append(ch)
                    }
                    i += 1
                }
            }
        }
        return units
    }

    static func decidePunctuation(
        units: [Unit],
        probs: [[Double]]
    ) -> (chosen: [Character?], inserted: Int, upgraded: Int) {
        let count = units.count
        guard count > 0, probs.count == count else { return ([], 0, 0) }
        var chosen = units.map(\.originalPunct)
        var gaps = Array(repeating: 0.0, count: count)
        for i in 0..<count {
            gaps[i] = i + 1 < count ? max(0, units[i + 1].start - units[i].end) : 9.9
        }

        func nextPrefix(after index: Int) -> String {
            guard index + 1 < count else { return "" }
            let a = units[index + 1].text
            let b = index + 2 < count ? units[index + 2].text : ""
            return a + b
        }

        func blocksPeriod(after index: Int) -> Bool {
            let next = nextPrefix(after: index)
            return noPeriodBeforePrefixes.contains { next.hasPrefix($0) }
        }

        func blocksInsert(after index: Int) -> Bool {
            guard index + 1 < count, let first = units[index + 1].text.first else { return false }
            return noInsertBeforeChars.contains(first)
        }

        func bestMark(for p: [Double]) -> (mark: Character, prob: Double) {
            var bestIdx = 2
            for idx in 3...5 where p[idx] > p[bestIdx] { bestIdx = idx }
            var mark = punctuationChoices[bestIdx - 2]
            if mark == "、", p[5] < 0.55 { mark = "，" }
            return (mark, p[bestIdx])
        }

        // 階段 1：高信心補缺標點、長停頓補逗號，以及高信心將逗號升級為句號／問號。
        for i in 0..<count {
            let p = probs[i]
            let (bestMk, bestP) = bestMark(for: p)
            let pEnd = p[3] + p[4]
            let endMark: Character = p[4] > p[3] ? "？" : "。"
            let gap = gaps[i]

            if chosen[i] == nil {
                if !blocksInsert(after: i) {
                    if bestP >= 0.48 || (gap >= 0.30 && bestP >= 0.25) {
                        var candidate = bestMk
                        if sentenceEndMarks.contains(candidate), blocksPeriod(after: i) {
                            candidate = "，"
                        }
                        chosen[i] = candidate
                    } else if gap >= 0.65 && i < count - 1 {
                        chosen[i] = "，"
                    }
                }
            } else if chosen[i] == "，" {
                if !blocksPeriod(after: i),
                   pEnd >= 0.45 || (gap >= 0.40 && pEnd >= 0.28) {
                    chosen[i] = endMark
                }
            }
        }

        // 階段 2：剩餘連續 16 字以上完全無標點的長段，挑段內最自然的斷點補標點。
        var runStart = 0
        for i in 0...count {
            if i == count || chosen[i] != nil {
                let spanEnd = min(i, count - 1)
                if runStart <= spanEnd {
                    let charLen = (runStart...spanEnd).reduce(0) { $0 + units[$1].text.count }
                    if charLen >= 16, spanEnd - runStart >= 8 {
                        var bestIdx = -1
                        var bestScore = 0.22
                        var bestMk: Character = "，"
                        var leftChars = 0
                        for j in runStart..<spanEnd {
                            leftChars += units[j].text.count
                            let rightChars = charLen - leftChars
                            if leftChars >= 4, rightChars >= 4, !blocksInsert(after: j) {
                                let p = probs[j]
                                let pAny = p[2] + p[3] + p[4] + p[5]
                                let score = pAny + (gaps[j] >= 0.20 ? 0.15 : 0.0)
                                if score > bestScore {
                                    bestScore = score
                                    bestIdx = j
                                    var mk = bestMark(for: p).mark
                                    if sentenceEndMarks.contains(mk), blocksPeriod(after: j) { mk = "，" }
                                    bestMk = mk
                                }
                            }
                        }
                        if bestIdx != -1 { chosen[bestIdx] = bestMk }
                    }
                }
                runStart = i + 1
            }
        }

        // 階段 3：剩餘超過 32 字仍無句末標點的長句，挑選句內最合適的逗號升級為句號／問號。
        var sentStart = 0
        for i in 0...count {
            if i == count || chosen[i].map(sentenceEndMarks.contains) == true {
                let spanEnd = min(i, count - 1)
                var curStart = sentStart
                while curStart < spanEnd {
                    let remLen = (curStart...spanEnd).reduce(0) { $0 + units[$1].text.count }
                    if remLen < 32 { break }
                    var bestIdx = -1
                    var bestScore = 0.22
                    var bestMk: Character = "。"
                    var leftChars = 0
                    for j in curStart..<spanEnd {
                        leftChars += units[j].text.count
                        let rightChars = remLen - leftChars
                        if chosen[j] == "，", leftChars >= 8, rightChars >= 8, !blocksPeriod(after: j) {
                            let p = probs[j]
                            let pEnd = p[3] + p[4]
                            let score = pEnd + (gaps[j] >= 0.25 ? 0.12 : 0.0)
                            if score > bestScore {
                                bestScore = score
                                bestIdx = j
                                bestMk = p[4] > p[3] ? "？" : "。"
                            }
                        }
                    }
                    if bestIdx == -1 { break }
                    chosen[bestIdx] = bestMk
                    curStart = bestIdx + 1
                }
                sentStart = i + 1
            }
        }

        // 階段 4：講者段尾補齊句末標點。
        let last = count - 1
        if chosen[last] == nil || chosen[last] == "，" {
            let p = probs[last]
            chosen[last] = (p[4] > p[3] && p[4] >= 0.30) ? "？" : "。"
        }

        var inserted = 0
        var upgraded = 0
        for i in 0..<count {
            if units[i].originalPunct == nil, chosen[i] != nil {
                inserted += 1
            } else if units[i].originalPunct != chosen[i], chosen[i] != nil {
                upgraded += 1
            }
        }
        return (chosen, inserted, upgraded)
    }

    /// 依句末標點將單講者段落切分成一句一段的 TranscriptSegment，並嚴格維持時間單調遞增。
    static func rebuildSegments(
        units: [Unit],
        punctuation: [Character?],
        speaker: String?,
        minStart: Double
    ) -> [TranscriptSegment] {
        guard units.count == punctuation.count else { return [] }
        var result: [TranscriptSegment] = []
        var currentWords: [TimedWord] = []
        var floorTime = minStart

        func flush() {
            guard !currentWords.isEmpty else { return }
            let rawStart = currentWords.first!.start
            let rawEnd = currentWords.last!.end
            let start = max(floorTime, rawStart)
            let end = max(start, rawEnd)
            // 修剪邊界純空白，保留句中原有英數空格。
            if let first = currentWords.first {
                let trimmed = first.text.drop { $0.isWhitespace }
                currentWords[0].text = String(trimmed)
            }
            if let lastIndex = currentWords.indices.last {
                var text = currentWords[lastIndex].text
                while let c = text.last, c.isWhitespace { text.removeLast() }
                currentWords[lastIndex].text = text
            }
            let text = currentWords.map(\.text).joined()
            if !text.isEmpty {
                result.append(TranscriptSegment(
                    start: start,
                    end: end,
                    text: text,
                    speaker: speaker,
                    words: currentWords
                ))
                floorTime = end
            }
            currentWords.removeAll(keepingCapacity: true)
        }

        for i in units.indices {
            let u = units[i]
            var piece = u.leading + u.text
            if let mark = punctuation[i] {
                piece.append(mark)
            }
            piece += u.trailing
            let wStart = max(floorTime, currentWords.last?.end ?? floorTime, u.start)
            let wEnd = max(wStart, u.end)
            currentWords.append(TimedWord(text: piece, start: wStart, end: wEnd))
            if let mark = punctuation[i], sentenceEndMarks.contains(mark) {
                flush()
            }
        }
        flush()
        return result
    }

    private static func toSimplifiedSingleChar(_ text: String) -> String {
        guard let converted = text.applyingTransform(.init("Hant-Hans"), reverse: false),
              let first = converted.first
        else { return text }
        return String(first)
    }
}
