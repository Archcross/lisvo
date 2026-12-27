import Foundation
import Testing
@testable import TranscriberCore

@Suite struct PrecisionPunctuationTests {
    private struct StubPredictor: PunctuationPredictor {
        let handler: @Sendable ([[String]]) throws -> [[[Double]]]
        func predict(_ turns: [[String]], status: @Sendable (String) -> Void) async throws -> [[[Double]]] {
            try handler(turns)
        }
    }

    private func flatProb(_ markIndex: Int = 1, value: Double = 0.9) -> [Double] {
        var row = Array(repeating: (1.0 - value) / 5.0, count: 6)
        row[markIndex] = value
        return row
    }

    private func makeSegment(_ text: String, speaker: String? = "講者 1", start: Double = 0, step: Double = 0.2) -> TranscriptSegment {
        var words: [TimedWord] = []
        var t = start
        for ch in text {
            words.append(TimedWord(text: String(ch), start: t, end: t + step))
            t += step
        }
        return TranscriptSegment(start: start, end: t, text: text, speaker: speaker, words: words)
    }

    @Test func insertsPunctuationAndSplitsIntoMonotonicSentences() async throws {
        let seg = makeSegment("今天開會確認排程明天早上就會正式發布大家沒有問題吧", speaker: "講者 1", start: 1.0, step: 0.2)
        let predictor = StubPredictor { turns in
            #expect(turns.count == 1)
            let n = turns[0].count
            var probs = Array(repeating: flatProb(1, value: 0.95), count: n)
            // 「今天開會確認排程」(8字 -> index 7) 後給高信心句號
            probs[7] = flatProb(3, value: 0.85)
            // 「明天早上就會正式發布」(10字 -> index 17) 後給高信心逗號
            probs[17] = flatProb(2, value: 0.80)
            // 句尾給高信心問號
            probs[n - 1] = flatProb(4, value: 0.88)
            return [probs]
        }

        let res = try await PrecisionPunctuation.run([seg], predictor: predictor)
        #expect(res.segments.count == 2)
        #expect(res.segments[0].text == "今天開會確認排程。")
        #expect(res.segments[1].text == "明天早上就會正式發布，大家沒有問題吧？")
        #expect(res.inserted == 3)
        #expect(PrecisionPunctuation.skeleton(of: [seg]) == PrecisionPunctuation.skeleton(of: res.segments))
        #expect(res.segments[0].end <= res.segments[1].start + 0.001)
        #expect(res.segments.allSatisfy { $0.words.map(\.text).joined() == $0.text })
    }

    @Test func protectsConjunctionsFromWrongPeriodOrComma() async throws {
        let seg = makeSegment("因為大家手邊都很忙，所以我們先確認進度跟時程", speaker: "講者 1")
        let predictor = StubPredictor { turns in
            let n = turns[0].count
            var probs = Array(repeating: flatProb(1, value: 0.95), count: n)
            // 「忙」(index 8) 後是「所以」，不應把逗號升級成句號
            probs[8] = flatProb(3, value: 0.80)
            // 「度」(index 17) 後是「跟」，不應在並列連詞前插入逗號
            probs[17] = flatProb(2, value: 0.85)
            probs[n - 1] = flatProb(3, value: 0.90)
            return [probs]
        }

        let res = try await PrecisionPunctuation.run([seg], predictor: predictor)
        let joined = res.segments.map(\.text).joined()
        #expect(joined == "因為大家手邊都很忙，所以我們先確認進度跟時程。")
    }

    @Test func usesAcousticPauseToInsertCommaAndUpgradePeriod() async throws {
        let words = [
            TimedWord(text: "這", start: 0.0, end: 0.2),
            TimedWord(text: "個", start: 0.2, end: 0.4),
            TimedWord(text: "方", start: 0.4, end: 0.6),
            TimedWord(text: "案", start: 0.6, end: 0.8),
            // 0.7 秒明顯停頓，模型只給中等逗號機率
            TimedWord(text: "我", start: 1.5, end: 1.7),
            TimedWord(text: "們", start: 1.7, end: 1.9),
            TimedWord(text: "先", start: 1.9, end: 2.1),
            TimedWord(text: "測", start: 2.1, end: 2.3),
            TimedWord(text: "試，", start: 2.3, end: 2.5),
            // 0.5 秒停頓，模型給中等句號機率（0.32）應升級為句號
            TimedWord(text: "明", start: 3.0, end: 3.2),
            TimedWord(text: "天", start: 3.2, end: 3.4),
            TimedWord(text: "再", start: 3.4, end: 3.6),
            TimedWord(text: "談", start: 3.6, end: 3.8),
        ]
        let seg = TranscriptSegment(start: 0.0, end: 3.8, text: words.map(\.text).joined(), speaker: "講者 1", words: words)
        let predictor = StubPredictor { turns in
            let n = turns[0].count
            var probs = Array(repeating: flatProb(1, value: 0.95), count: n)
            probs[3] = [0.0, 0.65, 0.30, 0.03, 0.01, 0.01]
            probs[8] = [0.0, 0.10, 0.55, 0.32, 0.02, 0.01]
            probs[n - 1] = flatProb(3, value: 0.90)
            return [probs]
        }

        let res = try await PrecisionPunctuation.run([seg], predictor: predictor)
        #expect(res.segments.count == 2)
        #expect(res.segments[0].text == "這個方案，我們先測試。")
        #expect(res.segments[1].text == "明天再談。")
    }

    @Test func preservesEnglishSpacingAndSeparatesSpeakers() async throws {
        let s1 = TranscriptSegment(
            start: 0, end: 2.0,
            text: "這個 API 測試超過 100 MB 會變慢",
            speaker: "講者 1",
            words: [TimedWord(text: "這個 API 測試超過 100 MB 會變慢", start: 0, end: 2.0)]
        )
        let s2 = makeSegment("好那我們改寫成串流讀取", speaker: "講者 2", start: 2.2, step: 0.2)
        let predictor = StubPredictor { turns in
            #expect(turns.count == 2)
            #expect(turns[0].contains("api"))
            #expect(turns[0].contains("mb"))
            #expect(turns[0].first == "这")
            return turns.map { turn in
                var p = Array(repeating: flatProb(1, value: 0.95), count: turn.count)
                p[turn.count - 1] = flatProb(3, value: 0.90)
                return p
            }
        }

        let res = try await PrecisionPunctuation.run([s1, s2], predictor: predictor)
        #expect(res.segments.count == 2)
        #expect(res.segments[0].speaker == "講者 1")
        #expect(res.segments[1].speaker == "講者 2")
        #expect(res.segments[0].text == "這個 API 測試超過 100 MB 會變慢。")
        #expect(res.segments[1].text == "好那我們改寫成串流讀取。")
        #expect(PrecisionPunctuation.skeleton(of: [s1, s2]) == PrecisionPunctuation.skeleton(of: res.segments))
    }

    @Test func breaksLongPunctuationFreeRunAndLongCommaSentence() async throws {
        // 36 字長句：前 19 字無標點到「後，」，後半 17 字無標點
        let seg = makeSegment("我們昨天針對資料庫索引做完完整壓測之後，發現查詢時間從三秒縮短到零點二秒左右", speaker: "講者 1")
        let predictor = StubPredictor { turns in
            let n = turns[0].count
            var probs = Array(repeating: flatProb(1, value: 0.95), count: n)
            // 「索引」(index 10) 給 0.28 逗號機率 -> 階段 2 補逗號
            probs[10] = [0.0, 0.70, 0.28, 0.01, 0.01, 0.0]
            // 「之後，」(index 18) 給 0.30 句號機率 -> 階段 3 升級句號
            probs[18] = [0.0, 0.10, 0.58, 0.30, 0.01, 0.01]
            // 「時間」(index 24) 給 0.26 逗號機率 -> 階段 2 補逗號
            probs[24] = [0.0, 0.72, 0.26, 0.01, 0.01, 0.0]
            probs[n - 1] = flatProb(3, value: 0.90)
            return [probs]
        }

        let res = try await PrecisionPunctuation.run([seg], predictor: predictor)
        #expect(res.segments.count == 2)
        #expect(res.segments[0].text == "我們昨天針對資料庫索引，做完完整壓測之後。")
        #expect(res.segments[1].text == "發現查詢時間，從三秒縮短到零點二秒左右。")
    }

    /// 指定位置給高信心標點，其他位置都不加標點。
    private func marks(_ marks: [Int: Int] = [:]) -> StubPredictor {
        StubPredictor { turns in
            turns.map { turn in turn.indices.map { flatProb(marks[$0] ?? 1, value: 0.95) } }
        }
    }

    @Test(arguments: [
        ("成長了20%", "成長了20%。"),
        ("成長了20%，明年再看", "成長了20%，明年再看。"),
        ("我用C++，他用Go", "我用C++，他用Go。"),
        ("他說「可以」，我就做", "他說「可以」，我就做。"),
        ("這個……再看看", "這個……再看看。"),
        ("版本3.5在10:30發布，共1,000份", "版本3.5在10:30發布，共1,000份。"),
        ("真的嗎？！", "真的嗎？！"),
    ])
    func keepsSymbolsInOrder(input: String, expected: String) async throws {
        let result = try await PrecisionPunctuation.run([makeSegment(input)], predictor: marks())
        #expect(result.segments.map(\.text).joined() == expected)
    }

    @Test func insertsAroundSymbolsCorrectly() async throws {
        func text(_ input: String, _ positions: [Int: Int]) async throws -> [String] {
            let segment = TranscriptSegment(start: 0, end: 4, text: input, speaker: "講者 1",
                                            words: [TimedWord(text: input, start: 0, end: 4)])
            return try await PrecisionPunctuation.run([segment], predictor: marks(positions)).segments.map(\.text)
        }
        #expect(try await text("成長20%明年再看", [2: 3]) == ["成長20%。", "明年再看。"])
        #expect(try await text("他說「可以」我就做", [1: 2, 3: 3]) == ["他說，「可以」。", "我就做。"])
        #expect(try await text("他先走「好」是我說的", [2: 3]) == ["他先走。", "「好」是我說的。"])
        #expect(try await text("先付$50再說", [1: 2]) == ["先付，$50再說。"])
        // 「GPT-4」中間不能插標點。
        #expect(try await text("我用GPT-4來做", [2: 2]) == ["我用GPT-4來做。"])
    }

    @Test func shortInterjectionDoesNotEndTheSentence() async throws {
        let first = makeSegment("我們明天早上要先", speaker: "講者 1", start: 0)
        let reply = makeSegment("嗯", speaker: "未知講者", start: 1.6)
        let rest = makeSegment("把文件送出去", speaker: "講者 1", start: 1.8)
        let result = try await PrecisionPunctuation.run([first, reply, rest], predictor: marks())
        #expect(result.segments.map(\.text) == ["我們明天早上要先", "嗯。", "把文件送出去。"])
        #expect(result.segments.map(\.speaker) == ["講者 1", "未知講者", "講者 1"])

        // 對方說了完整的話，或原講者隔很久才開口，就照常結束。
        let longReply = makeSegment("我覺得可以喔", speaker: "講者 2", start: 1.6)
        let answered = try await PrecisionPunctuation.run([first, longReply, rest], predictor: marks())
        #expect(answered.segments.first?.text == "我們明天早上要先。")
        let later = makeSegment("把文件送出去", speaker: "講者 1", start: 9)
        let paused = try await PrecisionPunctuation.run([first, reply, later], predictor: marks())
        #expect(paused.segments.first?.text == "我們明天早上要先。")
    }

    @Test func overlappingSpeakersKeepTheirOwnTimes() async throws {
        let input = [
            makeSegment("我們明天早上要先開會", speaker: "講者 1", start: 0, step: 1),
            makeSegment("好我已經知道了", speaker: "講者 2", start: 4, step: 0.2),
        ]
        let result = try await PrecisionPunctuation.run(input, predictor: marks())
        #expect(result.segments.map(\.start) == input.map(\.start))
        #expect(result.segments.map(\.end) == input.map(\.end))
    }

    @Test func splitsVeryLongSentenceWithoutChangingPunctuation() async throws {
        let part = "這次專案的時間比較趕所以大家要先把手上的工作排好"
        let input = (0..<4).map { makeSegment(part, start: Double($0) * 6) }
        let result = try await PrecisionPunctuation.run(input, predictor: marks())
        #expect(result.segments.count > 1)
        #expect(result.segments.allSatisfy { $0.text.count <= 51 })
        #expect(result.segments.map(\.text).joined().filter(\.isLetter) == String(repeating: part, count: 4))
        #expect(result.segments.allSatisfy { $0.words.map(\.text).joined() == $0.text })
    }
}
