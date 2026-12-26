import Foundation
import Testing
@testable import TranscriberCore

@Suite struct PrecisionReviewTests {
    typealias Clip = QwenWorker.Chunk
    let engine = PrecisionEngine(compare: true, notice: { _ in })
    let base = Clip(start: 0, end: 24, text: "需要群線才能進入。")
    let apple = TranscriptSegment(start: 1, end: 9, text: "需要權限才能進入")
    let next = Clip(start: 24, end: 48, text: "檢查權限，確認權限。")

    @Test func recoversOnlyFromIndependentMentions() async throws {
        let result = try await engine.combine([base, next], apple: [apple], chooser: nil, onEvent: { _ in })
        #expect(result.segments.first?.text == "需要權限才能進入。")
        #expect(result.segments.first?.words.map(\.text).joined() == "需要權限才能進入。")
        let once = Clip(start: 24, end: 48, text: "請檢查權限。")
        let less = try await engine.combine([base, once], apple: [apple], chooser: nil, onEvent: { _ in })
        #expect(less.segments.first?.text == base.text)
        let repeated = Clip(start: 24, end: 48, text: "群線、權限、權限。")
        let conflict = try await engine.combine([base, repeated], apple: [apple], chooser: nil, onEvent: { _ in })
        #expect(conflict.segments.first?.text == base.text)
    }

    @Test func requiresLocalContextAndChecksBothReadings() async throws {
        for (text, accept) in [("真的需要權限", true), ("別處權限設定", false),
                               ("需要權限，還需要群線", false), ("", false)] {
            let result = try await engine.combine([base], apple: [apple], chooser: nil, recheck: { windows in
                #expect(windows.count == 1)
                #expect(windows.first?.end == 14)
                return [Clip(start: 0, end: 14, text: text)]
            }, onEvent: { _ in })
            #expect(result.segments.map(\.text).joined() == (accept ? "需要權限才能進入。" : base.text))
        }
    }

    @Test func protectsFailedRechecks() async throws {
        let result = try await engine.combine([base], apple: [apple], chooser: nil, recheck: { _ in
            throw QwenError.recognition
        }, onEvent: { _ in })
        #expect(result.segments.first?.text == base.text)
        await #expect(throws: CancellationError.self) {
            _ = try await engine.combine([base], apple: [apple], chooser: nil, recheck: { _ in
                throw CancellationError()
            }, onEvent: { _ in })
        }
    }

    @Test func clipsWindowsAtBothEnds() {
        let start = QwenWorker.Window(center: 1, duration: 52)
        let end = QwenWorker.Window(center: 51, duration: 52)
        let middle = QwenWorker.Window(center: 19, duration: 52)
        #expect(start.start == 0 && start.end == 14)
        #expect(end.start == 38 && end.end == 52)
        #expect(middle.start == 12 && middle.end == 26)
    }

    @Test func protectsUnrelatedWordsNumbersAndNames() {
        for (a, b) in [("數量四次", "十次"), ("他叫全力", "權利"), ("新的產品", "設計"), ("這是不同", "普通")] {
            #expect(PrecisionReview.Candidate(text: Array(a), range: 2..<4, replacement: b, time: 1) == nil)
        }
    }
}

@Suite struct ExpandedReviewTests {
    private func review(_ first: String, _ apple: String, evidence: String = "") -> PrecisionReview {
        let alignment = PrecisionAlignment(chunk: .init(start: 0, end: 24, text: first),
            apple: [TimedWord(text: apple, start: 0, end: 22)])
        let other = PrecisionAlignment(chunk: .init(start: 24, end: 48, text: evidence), apple: [])
        return PrecisionReview(alignments: [alignment, other])
    }

    @Test func thirdReadingNeedsIndependentSupport() {
        let qwen = "確認牽扯在哪裡"
        let apple = "確認韆層在哪裡"
        let strong = review(qwen, apple, evidence: "簽呈送出，簽呈核准，追蹤簽呈。")
        #expect(strong.repeated.map { $0.candidate.other } == ["簽呈"])
        #expect(review(qwen, apple, evidence: "簽呈送出，追蹤簽呈。").repeated.isEmpty)
        #expect(review("確認計畫在哪裡", apple, evidence: "簽呈送出，簽呈核准，追蹤簽呈。").repeated.isEmpty)
    }

    @Test func protectsExistingWords() {
        let test = review("通知人資處辦理", "通知人之處辦理", evidence: "改進之處，不足之處。")
        #expect(test.requests.isEmpty && test.repeated.isEmpty)
        let same = review("這裡排成一列", "這裡排程一列", evidence: "排程、排程、排程、排程")
        #expect(same.repeated.isEmpty)
    }

    @Test func twoSidedContextRequiredForGrammar() throws {
        let test = review("大家舒服我願意說", "大家舒服會願意說")
        let item = try #require(test.requests.first?.candidate)
        #expect(item.supported(by: "大家舒服，會願意說。"))
        #expect(!item.supported(by: "大家舒服會說。"))
        #expect(!item.supported(by: "大家舒服我願意說，舒服會願意說。"))
        #expect(review("大家舒服不願意說", "大家舒服會願意說").requests.isEmpty)
    }

    @Test func nearbyDifferenceDoesNotSuppressWholeWord() {
        let test = review("看看手編的資料吧", "看看手邊的撕掉吧")
        #expect(test.requests.contains { $0.candidate.other == "手邊" })
        #expect(test.corrections(replays: []).isEmpty)
    }
}
