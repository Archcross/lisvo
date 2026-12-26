import Foundation
import Testing
@testable import TranscriberCore

@Suite struct VocabularyTests {
    typealias Clip = QwenWorker.Chunk

    private func lines(_ text: String) -> [TranscriptSegment] {
        let clip = Clip(start: 0, end: 20, text: text)
        return PrecisionAlignment(chunk: clip, apple: []).segments(text)
    }
    private func run(_ text: String, _ replay: String, _ terms: String) -> String {
        var output = lines(text)
        let count = VocabularyReview.apply(replay, vocabulary: Vocabulary(terms), to: &output)
        #expect((count > 0) == (output.map(\.text).joined() != text))
        #expect(output.allSatisfy { $0.words.map(\.text).joined() == $0.text })
        return output.map(\.text).joined()
    }

    @Test func parsesUserText() {
        let list = Vocabulary(" 青禾、山湖居\nNora,nora，A\n這個詞有!符號；" + String(repeating: "長", count: 21))
        #expect(list.terms == ["青禾", "山湖居", "Nora"])
        #expect(list.ignored == 4)
        #expect(Vocabulary("").terms.isEmpty)
        let many = (0..<70).map { "Name\($0)" }.joined(separator: "\n")
        #expect(Vocabulary(many).terms.count == Vocabulary.limit)
        #expect(Vocabulary(many).ignored == 10)
    }

    @Test func adoptsOnlyListedWords() {
        // 重聽稿少了「嗯」、改了「它」，都不能帶進來。
        #expect(run("嗯我們家的清河出貨，它其實沒有送。", "我們家的青禾出貨他其實沒有送", "青禾") == "嗯我們家的青禾出貨，它其實沒有送。")
        #expect(run("聽說這週杉胡俱說假日比較忙", "聽說這週山湖居說假日比較忙", "山湖、山湖居") == "聽說這週山湖居說假日比較忙")
        #expect(run("昨天諾拉已經到車站", "昨天Nora已經到車站", "Nora") == "昨天Nora已經到車站")
    }

    @Test func rejectsUnsupportedChanges() {
        #expect(run("桌上那杯紅茶還沒有喝", "桌上那杯綠茶還沒有喝", "綠茶") == "桌上那杯紅茶還沒有喝")
        #expect(run("我們家的清河出貨", "你們店青禾需要出貨", "青禾") == "我們家的清河出貨")
        #expect(run("我們家的出貨資料", "我們家的青禾出貨資料", "青禾") == "我們家的出貨資料")
        #expect(run("我們家的清河出貨", "我們家的青禾出貨", "白露") == "我們家的清河出貨")
        #expect(run("我們家的清，河出貨", "我們家的青禾出貨", "青禾") == "我們家的清，河出貨")
        #expect(run("總共有30個出貨", "總共有crab個出貨", "crab") == "總共有30個出貨")
    }

    @Test func keepsTimingAndPunctuation() {
        var output = lines("我們家的清河，出貨沒有送。")
        let before = output[0].words
        #expect(VocabularyReview.apply("我們家的青禾出貨沒有送", vocabulary: Vocabulary("青禾"), to: &output) == 1)
        #expect(output.map(\.text).joined() == "我們家的青禾，出貨沒有送。")
        #expect(output[0].words[4].start == before[4].start && output[0].words[4].end == before[5].end)
        #expect(output[0].words.count == before.count - 1)
    }

    @Test func engineUsesVocabularyOnlyInPreciseMode() async throws {
        let clip = Clip(start: 0, end: 10, text: "我們家的清河出貨沒有送")
        for (compare, terms, expected) in [(true, "青禾", 1), (true, "", 0), (false, "青禾", 0)] {
            let calls = Counter()
            let engine = PrecisionEngine(compare: compare, notice: { _ in }, vocabulary: Vocabulary(terms))
            let result = try await engine.combine([clip], apple: [], chooser: nil, recheck: { windows in
                await calls.add()
                #expect(windows == [QwenWorker.Window(start: 0, end: 10, vocabulary: "青禾")])
                return [Clip(start: 0, end: 10, text: "我們家的青禾出貨沒有送")]
            }, onEvent: { _ in })
            #expect(await calls.value == expected)
            #expect(result.segments.map(\.text).joined() == (expected == 1 ? "我們家的青禾出貨沒有送" : clip.text))
        }
    }

    @Test func failureKeepsDraft() async throws {
        let clip = Clip(start: 0, end: 10, text: "我們家的清河出貨沒有送")
        let engine = PrecisionEngine(compare: true, notice: { _ in }, vocabulary: Vocabulary("青禾"))
        let result = try await engine.combine([clip], apple: [], chooser: nil,
                                              recheck: { _ in throw QwenError.recognition }, onEvent: { _ in })
        #expect(result.segments.map(\.text).joined() == clip.text)
    }
}

private actor Counter {
    var value = 0
    func add() { value += 1 }
}
