import Foundation
import Testing
@testable import TranscriberCore

@Suite struct MultiCutReviewTests {
    typealias Clip = QwenWorker.Chunk
    typealias Reading = ReplyRecovery.Reading

    private func chunk(_ text: String, start: Double = 0) -> Clip {
        Clip(start: start, end: start+24, text: text)
    }

    private func aligned(_ clip: Clip, to apple: String) -> PrecisionAlignment {
        PrecisionAlignment(chunk: clip, apple: [TimedWord(text: apple, start: clip.start, end: clip.end)])
    }

    @Test func twoDifferentCutsMustAgreeOnWordsAndAnchors() throws {
        let line = "我們今天說到專業的規模。"
        let clip = chunk(line)
        let alignment = aligned(clip, to: line)
        let check = try #require(MultiCutReview(alignment, span: 6..<8, choices: ["專案"],
                                                chunk: clip, duration: clip.end, cuts: [3,5]))
        let windows = check.windows
        #expect(windows.count == 2 && windows[0] != windows[1])
        #expect(windows.allSatisfy { $0.start >= 0 && $0.end <= clip.end && $0.end-$0.start <= 14 })
        let reads = zip(windows,["今天說到專案的規模", "說到專案，的規模"]).map {
            Clip(start: $0.0.start, end: $0.0.end, text: $0.1)
        }
        #expect(check.accepted(reads, in: Array(line))?.replacement == "專案")
        #expect(check.accepted([reads[0]], in: Array(line)) == nil)
        #expect(check.accepted([reads[0],chunk("說到專案的成本")], in: Array(line)) == nil)
        #expect(check.accepted([reads[0],chunk("說到專案的規模，也說到專業的規模")], in: Array(line)) == nil)
        #expect(check.accepted(reads, in: Array("我們今天講到專業的規模。")) == nil)
        #expect(check.accepted(reads, in: Array("我們今天說到專長的規模。")) == nil)
        #expect(MultiCutReview(alignment, span: 6..<8, choices: ["專案"], chunk: clip,
                               duration: clip.end, cuts: [3,3]) == nil)
    }

    @Test func requiresSeparateMentionsAndProtectsNames() {
        let boundary = chunk("這裡提到專業的規模，我們再來決定。")
        #expect(aligned(boundary, to: "這裡提到專業的規模，我們再來確定。").contextGaps.isEmpty)
        let clip = chunk("這裡提到專業的規模，我們再來決定時間。")
        let original = aligned(clip, to: "這裡提到專業的規模，我們再來確定時間。")
        #expect(!original.contextGaps.isEmpty)
        let one = chunk("專案規模和專案執行跟專案管理", start: 24)
        let two = chunk("新專案在五月進行", start: 48)
        let a = aligned(one, to: one.text), b = aligned(two, to: two.text)
        #expect(MultiCutReview.plan([original,a], chunks: [clip,one])[0]?.isEmpty != false)
        #expect(MultiCutReview.plan([original,a,b], chunks: [clip,one,two])[0]?.first?.choices == ["專案"])
        let name = chunk("他們叫專業先生過來")
        #expect(MultiCutReview(aligned(name, to: name.text), span: 3..<5, choices: ["專案"],
                              chunk: name, duration: name.end, cuts: [3,5]) == nil)
    }

    @Test func replyAtQuestionBoundaryNeedsAgreement() async throws {
        let draft = chunk("請告訴我？我接著要怎麼做。")
        let alternative = TranscriptSegment(start: 0, end: 24, text: "請告訴我我接著想怎麼做")
        let engine = PrecisionEngine(compare: true, notice: { _ in })
        func run(_ content: String) async throws -> String {
            let result = try await engine.combine([draft], apple: [alternative], chooser: nil, recheck: { windows in
                windows.map { Clip(start: $0.start, end: $0.end, text: content) }
            }, onEvent: { _ in })
            return result.segments.map(\.text).joined()
        }
        #expect(try await run("請告訴我，好，接著要") == "請告訴我？好接著要怎麼做。")
        #expect(try await run("請告訴我，好，別人要") == draft.text)
    }

    @Test func repeatedRepliesRequireBothCopiesPlusTheExistingWord() {
        func check(_ text: String, _ context: String, _ left: String) -> Bool {
            ReplyRecovery.accepts(Reading(index: 0,total: 1,text: text,context: context,extended: true),
                                  left: left, right: "那就這樣")
        }
        #expect(check("了解了解","了解了解了解那就","好了解"))
        #expect(!check("了解了解","了解了解那就","好了解"))
        #expect(!check("了解了解","了解了解了解那就","了解了解"))
        #expect(!check("不行不行","不行不行不行那就","不行"))
        #expect(!check("好","好","知道好"))
        #expect(!check("好","","知道"))
    }

    @Test func widerReplayStripsOnlyAnExactRightAnchor() {
        func merge(_ context: String) -> [String] {
            let words = [TimedWord(text: "事情。",start: 0,end: 1),
                         TimedWord(text: "哦，",start: 1,end: 1.8),
                         TimedWord(text: "對",start: 1.8,end: 2)]
            var segments = [TranscriptSegment(start: 0,end: 2,text: "事情。哦，對",words: words)]
            let gaps = ReplyRecovery.plan(segments)
            let reading = Reading(index: 0,total: 1,text: context,context: context,extended: true)
            _ = ReplyRecovery.merge([reading],gaps: gaps,into: &segments)
            return segments.map(\.text)
        }
        #expect(merge("所以呢哦對") == ["事情。","所以呢","哦，對"])
        #expect(merge("所以呢哦好") == ["事情。哦，對"])
        #expect(merge("所以沒有哦對") == ["事情。哦，對"])
        #expect(merge("所以十萬哦對") == ["事情。哦，對"])
    }
}
