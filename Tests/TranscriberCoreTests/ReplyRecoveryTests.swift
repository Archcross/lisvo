import Foundation
import Testing
@testable import TranscriberCore

@Suite struct ReplyRecoveryTests {
    typealias Reading = ReplyRecovery.Reading

    private func sample(_ word: String, _ start: Double, _ end: Double, _ speaker: String?) -> TranscriptSegment {
        TranscriptSegment(start: start, end: end, text: word, speaker: speaker,
                          words: [TimedWord(text: word, start: start, end: end)])
    }

    @Test func expandedRepliesAreOffByDefault() {
        let settings = JobSettings(engine: .precise, language: .zhTW, speakerDetection: true, speakerCount: 2,
                                   polish: false, outputDirectory: URL(filePath: "/tmp"))
        #expect(!settings.recoverReplies)
    }

    @Test func focusedRecoveryLimitsContentAndKeepsSpeakerUnknown() throws {
        let input = [sample("可以。", 1, 1.2, "A"), sample("接下來", 1.52, 1.82, "B")]
        let gaps = ReplyRecovery.plan(input, focused: true)
        let gap = try #require(gaps.first)
        #expect(gap.focused && gap.boundary == nil)
        for text in ["好", "OK。", "同意", "嗯", "OK"] {
            var segments = input
            let response = Reading(index: 0, total: 1, text: text, context: text, extended: true)
            let count = ReplyRecovery.merge([response], gaps: gaps, into: &segments)
            if ["嗯", "OK"].contains(text) {
                #expect(count == 1 && segments[1].speaker == nil)
                #expect(segments.first == input.first && segments.last == input.last)
                #expect(segments[1].end == input[1].start)
            } else {
                #expect(count == 0 && segments == input)
            }
        }
    }

    @Test func independentReplyPreservesLabelsAndExistingText() {
        var segments = [sample("說完。", 1, 1.2, "A"), sample("接著", 2, 2.2, "B")]
        let input = segments
        let gaps = ReplyRecovery.plan(segments)
        #expect(gaps.count == 1)
        let response = Reading(index: 0, total: 1, text: "OK", context: "")
        #expect(ReplyRecovery.merge([response, response], gaps: gaps, into: &segments) == 1)
        #expect(segments.map(\.text) == ["說完。", "OK", "接著"])
        #expect(segments[0] == input[0] && segments[2] == input[1])
        #expect(segments[1].speaker == "B" && segments[1].start == 1.2 && segments[1].end == 2)
    }

    @Test func repairsStretchedWordAndSplitsWithoutLosingContent() throws {
        var line = sample("這樣，", 1, 1.2, "A")
        line.end = 2.4
        line.text += "他說"
        line.words.append(TimedWord(text: "他說", start: 1.2, end: 2.4))
        var segments = [line]
        let gaps = ReplyRecovery.plan(segments)
        let gap = try #require(gaps.first)
        #expect(abs(gap.end - 2.24) < 0.001 && !gap.handoff)
        #expect(ReplyRecovery.merge([Reading(index: 0, total: 1, text: "嗯", context: "")],
                                    gaps: gaps, into: &segments) == 1)
        #expect(segments.map(\.speaker) == ["A", nil, "A"])
        #expect(segments.map(\.text).joined() == "這樣，嗯他說")
        #expect(segments.allSatisfy { $0.text == $0.words.map(\.text).joined() && $0.end > $0.start })
        #expect(segments[1].end == segments[2].start)
        #expect(Set(segments.map(\.id)).count == 3)
    }

    @Test func noChangeForGapsWithoutEvidence() {
        let lines = [sample("我們",1,1.2,"A"), sample("繼續",1.3,1.5,"B")]
        #expect(ReplyRecovery.plan(lines).isEmpty)
        for (left, right, reply) in [("嗯那","這也","嗯嗯嗯"),("已說嗯","明天","嗯"),("好","嗯哼","嗯"),
                                      ("OK","那我","OK"),("我","報價","兩萬"),("先","討論","同意")] {
            #expect(!ReplyRecovery.accepts(Reading(index: 0,total: 1,text: reply,context: ""),
                                           left: left.lowercased(), right: right))
        }
    }

    @Test func repeatedContentMustBeHeardTwiceInContext() {
        let a = Reading(index: 0, total: 1, text: "明天", context: "明天明天再說")
        let b = Reading(index: 0, total: 1, text: "明天", context: "明天再說")
        #expect(ReplyRecovery.accepts(a, left: "說明天", right: "再說"))
        #expect(!ReplyRecovery.accepts(a, left: "明天明天", right: "再說"))
        #expect(!ReplyRecovery.accepts(b, left: "說明天", right: "再說"))
    }
}
