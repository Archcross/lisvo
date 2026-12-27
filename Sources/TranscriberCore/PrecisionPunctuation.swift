import Foundation

/// 精確模式專用的輕量標點與斷句優化。
///
/// 以「同一位講者連續發言」為單位，結合 CT-Transformer 標點機率與字詞時間停頓，
/// 只補強缺失標點、將過長句中適當逗號升級為句號／問號、補齊段尾標點，並依句末標點重新分段。
/// 除了補上的標點和升級的逗號，其他字元（含 %、引號、連字號等符號）一律照原順序保留。
enum PrecisionPunctuation {
    struct Unit: Equatable {
        let text: String
        let query: String
        var leading: String
        /// 這個字之後、下一個字之前的所有標點、符號與空白，照原文順序保留。
        var tail: String
        let start: Double
        let end: Double
        /// 原本的段落在這個字之後結束；句子過長時可沿用這個切點。
        var endsSegment = false

        /// 目前的斷句標點。同時有句末標點和其他標點時，以句末標點為準。
        var originalPunct: Character? {
            tail.last(where: PrecisionPunctuation.sentenceEndMarks.contains)
                ?? tail.last(where: PrecisionPunctuation.breakMarks.contains)
        }
    }

    struct Result {
        var segments: [TranscriptSegment]
        var inserted: Int
        var upgraded: Int
    }

    private static let breakMarks: Set<Character> = Set("，。？！、：；…—～,.?!:;")
    private static let sentenceEndMarks: Set<Character> = Set("。？！?!")
    /// 成對符號的開頭，以及要連著後面內容的符號。標點要放在這些符號之前。
    private static let openers: Set<Character> = Set("「『（《〈【〔［(“‘[{<$＄€£¥￥#＃@＠")
    /// 連接前後內容的符號，後面不插標點。
    private static let joiners: Set<Character> = Set("-–－_/／\\'’&＆·=~～+＋*×")
    /// 句子超過這個長度時另外切段，不改標點。
    private static let maxSegmentLength = 50
    /// 不超過這個長度的他人發言視為短插話，不當成原講者說完。
    private static let maxInterjectionLength = 4
    private static let maxInterjectionPause = 3.0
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
        let turns = joinAcrossInterjections(groups).filter { $0.contains { !parsed[$0].isEmpty } }
        guard !turns.isEmpty else { return Result(segments: segments, inserted: 0, upgraded: 0) }

        let unitsByTurn = turns.map { $0.flatMap { parsed[$0] } }
        let predicted = try await predictor.predict(unitsByTurn.map { $0.map(\.query) }, status: status)
        guard predicted.count == turns.count else { throw PunctuationError.inference }

        var rebuilt = groups
        var totalInserted = 0
        var totalUpgraded = 0
        for (index, turn) in turns.enumerated() {
            let units = unitsByTurn[index]
            guard predicted[index].count == units.count else { continue }
            let (chosen, _, _) = decidePunctuation(units: units, probs: predicted[index])
            var offset = 0
            for group in turn where !parsed[group].isEmpty {
                let own = parsed[group]
                let marks = Array(chosen[offset..<offset + own.count])
                offset += own.count
                let candidate = rebuildSegments(units: own, punctuation: marks, speaker: groups[group].first?.speaker)
                // 補標點以外的字元有任何差異，就保留原段落。
                guard !candidate.isEmpty, skeleton(of: candidate) == skeleton(of: groups[group]) else { continue }
                rebuilt[group] = candidate
                let changes = countChanges(units: own, chosen: marks)
                totalInserted += changes.inserted
                totalUpgraded += changes.upgraded
            }
        }
        let output = rebuilt.flatMap { $0 }
        return Result(segments: output, inserted: totalInserted, upgraded: totalUpgraded)
    }

    /// 除了空白和這個步驟可以更動的標點以外，全部字元都要一致。
    static func skeleton(of segments: [TranscriptSegment]) -> String {
        String(segments.flatMap(\.text).filter { !$0.isWhitespace && !"，。？、".contains($0) })
    }

    /// 同一講者的話只被短插話隔開時，前後合在一起判斷標點，避免把沒說完的句子結束掉。
    static func joinAcrossInterjections(_ groups: [[TranscriptSegment]]) -> [[Int]] {
        var turns: [[Int]] = []
        var turnOfGroup: [Int] = []
        for index in groups.indices {
            if index >= 2,
               let speaker = groups[index].first?.speaker, speaker == groups[index - 2].first?.speaker,
               let next = groups[index].first, let previous = groups[index - 2].last,
               next.start - previous.end <= maxInterjectionPause,
               groups[index - 1].flatMap(\.text).filter({ $0.isLetter || $0.isNumber }).count <= maxInterjectionLength {
                let turn = turnOfGroup[index - 2]
                turns[turn].append(index)
                turnOfGroup.append(turn)
            } else {
                turnOfGroup.append(turns.count)
                turns.append([index])
            }
        }
        return turns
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
        var units: [Unit] = []
        var pendingLeading = ""

        for segment in segments {
            let matches = !segment.words.isEmpty && segment.words.map(\.text).joined() == segment.text
            let words = matches ? segment.words
                : [TimedWord(text: segment.text, start: segment.start, end: segment.end)]
            for word in words where !word.text.isEmpty {
                let chars = Array(word.text)
                let step = max(0, word.end - word.start) / Double(chars.count)
                var i = 0
                while i < chars.count {
                    let ch = chars[i]
                    guard ch.isLetter || ch.isNumber else {
                        if units.isEmpty { pendingLeading.append(ch) } else { units[units.count - 1].tail.append(ch) }
                        i += 1
                        continue
                    }
                    var j = i + 1
                    if isASCIIWord(ch) {
                        while j < chars.count, isASCIIWord(chars[j]) { j += 1 }
                    }
                    let token = String(chars[i..<j])
                    let start = word.start + step * Double(i)
                    units.append(Unit(
                        text: token,
                        query: isASCIIWord(ch) ? token.lowercased() : toSimplifiedSingleChar(token),
                        leading: pendingLeading,
                        tail: "",
                        start: start,
                        end: max(start, word.start + step * Double(j))
                    ))
                    pendingLeading = ""
                    i = j
                }
            }
            if !units.isEmpty { units[units.count - 1].endsSegment = true }
        }
        return units
    }

    private static func isASCIIWord(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber)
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
            if noInsertBeforeChars.contains(first) { return true }
            let tail = units[index].tail
            guard !tail.contains(where: \.isWhitespace) else { return false }
            // 「GPT-4」「A/B」這類連在一起的英數，以及連字號之後，都不能插標點。
            if let last = units[index].text.last, isASCIIWord(last), isASCIIWord(first) { return true }
            guard let symbol = tail.last, joiners.contains(symbol) else { return false }
            // 「C++」這類詞尾加號後面接中文時，可以插標點。
            return !tail.allSatisfy { "+＋".contains($0) }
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

        let changes = countChanges(units: units, chosen: chosen)
        return (chosen, changes.inserted, changes.upgraded)
    }

    private static func countChanges(units: [Unit], chosen: [Character?]) -> (inserted: Int, upgraded: Int) {
        var inserted = 0
        var upgraded = 0
        for (unit, mark) in zip(units, chosen) where mark != nil && mark != unit.originalPunct {
            if unit.originalPunct == nil { inserted += 1 } else { upgraded += 1 }
        }
        return (inserted, upgraded)
    }

    /// 把選定的標點放進原有符號之間，其他字元的內容與順序都不變。
    static func punctuated(_ tail: String, original: Character?, chosen: Character?) -> String {
        guard let chosen, chosen != original else { return tail }
        var chars = Array(tail)
        if let original {
            guard let index = chars.lastIndex(of: original) else { return tail }
            chars[index] = chosen
        } else {
            // 放在 %、右引號等符號之後，空白和左引號之前。
            let index = chars.firstIndex { $0.isWhitespace || openers.contains($0) } ?? chars.count
            chars.insert(chosen, at: index)
        }
        return String(chars)
    }

    /// 屬於後一個字的部分（空白與左引號等），從前一個字的尾端拆出來。
    private static func splitTail(_ tail: String) -> (own: String, next: String) {
        let chars = Array(tail)
        var index = chars.count
        while index > 0, chars[index - 1].isWhitespace || openers.contains(chars[index - 1]) { index -= 1 }
        return (String(chars[..<index]), String(chars[index...]))
    }

    /// 過長的句子優先在標點或原本的段落邊界切開，挑停頓最長的位置；不改任何標點。
    private static func splitLong(_ range: Range<Int>, units: [Unit], punctuation: [Character?]) -> [Range<Int>] {
        let total = range.reduce(0) { $0 + units[$1].text.count }
        guard total > maxSegmentLength else { return [range] }
        var best: (index: Int, score: Double)?
        var left = 0
        for i in range.dropLast() {
            left += units[i].text.count
            guard left >= 8, total - left >= 8, punctuation[i] != nil || units[i].endsSegment else { continue }
            let gap = max(0, units[i + 1].start - units[i].end)
            // 停頓相近時選靠近中間的位置，避免切出很短的段落。
            let score = gap + 0.5 * Double(min(left, total - left)) / Double(total)
            if score > (best?.score ?? -1) { best = (i, score) }
        }
        guard let best else { return [range] }
        return splitLong(range.lowerBound..<best.index + 1, units: units, punctuation: punctuation)
            + splitLong(best.index + 1..<range.upperBound, units: units, punctuation: punctuation)
    }

    /// 依句末標點將單講者段落切分成一句一段。時間只在同一講者內維持遞增，不受其他講者影響。
    static func rebuildSegments(units: [Unit], punctuation: [Character?], speaker: String?) -> [TranscriptSegment] {
        guard !units.isEmpty, units.count == punctuation.count else { return [] }
        var ranges: [Range<Int>] = []
        var lower = 0
        for i in units.indices where i == units.count - 1 || punctuation[i].map(sentenceEndMarks.contains) == true {
            ranges += splitLong(lower..<i + 1, units: units, punctuation: punctuation)
            lower = i + 1
        }

        var result: [TranscriptSegment] = []
        var floorTime = 0.0
        var carried = ""
        for range in ranges {
            var words: [TimedWord] = []
            for i in range {
                let unit = units[i]
                var tail = punctuated(unit.tail, original: unit.originalPunct, chosen: punctuation[i])
                var next = ""
                if i == range.upperBound - 1, i < units.count - 1 { (tail, next) = splitTail(tail) }
                let start = max(floorTime, unit.start)
                let end = max(start, unit.end)
                words.append(TimedWord(text: carried + unit.leading + unit.text + tail, start: start, end: end))
                carried = next
                floorTime = end
            }
            words[0].text = String(words[0].text.drop(while: \.isWhitespace))
            while words[words.count - 1].text.last?.isWhitespace == true { words[words.count - 1].text.removeLast() }
            result.append(TranscriptSegment(
                start: words[0].start, end: floorTime, text: words.map(\.text).joined(), speaker: speaker, words: words
            ))
        }
        return result
    }

    private static func toSimplifiedSingleChar(_ text: String) -> String {
        guard let converted = text.applyingTransform(.init("Hant-Hans"), reverse: false),
              let first = converted.first
        else { return text }
        return String(first)
    }
}
