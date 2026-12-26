import Foundation
import Testing
@testable import TranscriberCore

@Suite struct SequenceRecoveryTests {
    @Test func needsTwoUniqueMatchingAnchors() {
        let heard = "說明的內容，嗯我知道"
        func recover(_ lines: [String], duration: Double = 0.75) -> String? {
            SequenceRecovery.bridge(lines, left: "請說明", right: "嗯我知道", duration: duration)
        }
        #expect(recover([heard, "先" + heard]) == "的內容")
        #expect(recover([heard]) == nil)
        #expect(recover([heard, "說明的方法，嗯我知道"]) == nil)
        #expect(recover([heard, "說明" + heard]) == nil)
        #expect(recover([heard, heard], duration: 0.1) == nil)
        for term in ["的五萬", "的內容不", "他的話", "的ABC"] {
            let sentence = "說明" + term + "嗯我"
            #expect(recover([sentence, sentence]) == nil)
        }
    }

    @Test func repetitionsRequireAdjacentSpeech() {
        #expect(SequenceRecovery.repeated("嗯嗯", context: "嗯嗯那", left: "了解", right: "那我"))
        #expect(!SequenceRecovery.repeated("嗯嗯", context: "嗯嗯對", left: "了解", right: "那我"))
        #expect(SequenceRecovery.repeated("OKOK", context: "了解OKOK那我", left: "了解", right: "那我"))
        #expect(!SequenceRecovery.repeated("OKOK", context: "了解OK那我", left: "了解", right: "那我"))
        #expect(!SequenceRecovery.repeated("OKOK", context: "OKOKOK那我", left: "OK", right: "那我"))
    }

    @Test func firstWordRequiresBothClipsAndKeepsOriginalEnd() throws {
        let words = [TimedWord(text: "覺得", start: 0.2, end: 0.6),
                     TimedWord(text: "在這裡工作", start: 0.6, end: 2)]
        let review = try #require(OpeningReview(text: "在這裡工作", apple: words, duration: 25))
        let clips = review.windows.map { QwenWorker.Chunk(start: 0, end: $0.end, text: "覺得在這裡工作") }
        let original = TimedWord(text: "在這裡工作", start: 0.2, end: 2)
        var lines = [TranscriptSegment(start: 0.2, end: 2, text: original.text, words: [original])]
        #expect(!review.apply([clips[0], clips[0]], to: &lines))
        #expect(!review.apply([clips[0], QwenWorker.Chunk(start: 0, end: clips[1].end, text: original.text)], to: &lines))
        #expect(review.apply(clips, to: &lines))
        #expect(lines[0].words == words && lines[0].end == 2)
        #expect(lines[0].text == "覺得在這裡工作")
        #expect(!review.apply(clips, to: &lines))
    }
}
