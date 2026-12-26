import Foundation
import Testing
@testable import TranscriberCore

@Suite struct SpokenReviewTests {
    typealias Clip = QwenWorker.Chunk
    let engine = PrecisionEngine(compare: true, notice: { _ in })

    private func words(_ phrase: String) -> [TimedWord] {
        phrase.enumerated().map { i, character in
            TimedWord(text: String(character), start: Double(i) * 0.15, end: Double(i+1) * 0.15)
        }
    }

    private func pair(_ draft: String, _ apple: String) -> PrecisionAlignment {
        PrecisionAlignment(chunk: Clip(start: 0, end: 24, text: draft), apple: words(apple))
    }

    @Test func missingWordKeepsPunctuationAndTiming() async throws {
        let draft = "大家準備，然後再討論。"
        let proposal = "大家準備，然後就再討論。"
        let initial = pair(draft, proposal).segments(draft)
        let result = try await engine.combine([Clip(start: 0, end: 24, text: draft)],
            apple: [TranscriptSegment(start: 0, end: 2, text: proposal, words: words(proposal))],
            chooser: nil, recheck: { windows in
                #expect(windows.count == 1)
                #expect(windows.first?.start == 0 && windows.first?.end == 9.5)
                return [Clip(start: 0, end: 9.5, text: proposal)]
            }, onEvent: { _ in })
        let after = result.segments.flatMap(\.words)
        #expect(after.map(\.text).joined() == proposal)
        #expect(result.segments.map(\.text).joined() == proposal)
        #expect(after.map(\.start) == initial.flatMap(\.words).map(\.start))
        #expect(after.map(\.end) == initial.flatMap(\.words).map(\.end))
    }

    @Test func unequalLengthsNeedMatchingContext() throws {
        let d = "我們想大家來"
        let alignment = pair(d, "我們可能大家來")
        let edit = try #require(alignment.spoken.first)
        #expect(edit.supported(by: "我們，可能大家來", in: Array(d)))
        #expect(!edit.supported(by: "可能大家來", in: Array(d)))
        #expect(!edit.supported(by: "我們可能大家來。我們想大家來", in: Array(d)))
        #expect(!edit.supported(by: "我們可能大家來", in: Array("我們要大家來")))
        #expect(alignment.segments(d, edits: [edit.position: edit]).first?.text == "我們可能大家來")
    }

    @Test func guardsBoundariesAndMeaning() {
        for (draft, alt) in [
            ("前面。然後", "前面了然後"), ("今天安排", "今天不安排"),
            ("費用萬元", "費用三萬元"), ("費用萬元", "費用一萬元"),
            ("請找開會", "請找陳開會"), ("這是他想的", "這是她想的"),
            ("我們再來", "我們再再來"), ("幫忙做", "幫忙再做")
        ] {
            #expect(pair(draft, alt).spoken.isEmpty)
        }
        var paused = words("大家就到了")
        for i in 2..<paused.count { paused[i].start += 1; paused[i].end += 1 }
        let clip = Clip(start: 0, end: 24, text: "大家到了")
        #expect(PrecisionAlignment(chunk: clip, apple: paused).spoken.isEmpty)
    }

    @Test func adjacentChecksShareWindowAndFailClosed() async throws {
        let draft = "大家到了門口回家"
        let alt = "大家就到了門口再回家"
        #expect(pair(draft, alt).spoken.count == 2)
        let response = try await engine.combine([Clip(start: 0, end: 24, text: draft)],
            apple: [TranscriptSegment(start: 0, end: 3, text: alt, words: words(alt))],
            chooser: nil, recheck: { windows in
                #expect(windows.count == 1)
                return []
            }, onEvent: { _ in })
        #expect(response.segments.first?.text == draft)
    }
}
