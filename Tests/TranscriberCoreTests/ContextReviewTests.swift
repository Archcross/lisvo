import Foundation
import Testing
import Synchronization
@testable import TranscriberCore

@Suite struct ContextReviewTests {
    typealias Clip = QwenWorker.Chunk
    private func review(_ text: String, _ apple: String, before: String = "") -> ContextReview {
        let chunk = Clip(start: 0, end: 20, text: text)
        let words = [TimedWord(text: apple, start: 0, end: 20)]
        return ContextReview(PrecisionAlignment(chunk: chunk, apple: words),
                             before: before, chunk: chunk, duration: 20)
    }

    @Test func usesTopicAndBothReadings() {
        let a = review("我們先做量化，再做職化分析。", "我們先做量化再做詞化分析")
        #expect(a.edits.map(\.replacement) == ["質化"])
        #expect(review("接下來做職化分析。", "接下來做詞化分析").edits.isEmpty)
        #expect(review("先看量化再做職化分析", "先看量化再做綠化分析").edits.isEmpty)
        #expect(review("先看量化再做職化分析", "先看量化再做職化分析").edits.isEmpty)
    }

    @Test func leavesCraftsAndTitlesAlone() {
        #expect(review("放在我手編的圍巾上，用毛線編織。", "放在我手邊的圍巾上用毛線編織").edits.isEmpty)
        #expect(review("我的主管叫官微喔", "我的主管叫官威喔").edits.isEmpty)
        #expect(review("請主管通知官微先生", "請主管通知官威先生").edits.isEmpty)
    }

    @Test func requiresRepeatedPatternAndSameVerb() {
        let text = "看看因繳未繳名單，還有因繳未繳金額。"
        #expect(review(text, text.replacingOccurrences(of: "因繳", with: "音角")).edits.map(\.replacement) == ["應","應"])
        #expect(review("看看因繳未繳名單", "看看音角未繳名單").edits.isEmpty)
        #expect(review("看看因繳未付名單還有因繳未付金額", "看看音角未付名單還有音角未付金額").edits.isEmpty)
    }

    @Test func repeatedPronounsNeedHumanContext() {
        let text = "其實它常來，但是它沒說，下週它會來。"
        let alt = text.replacingOccurrences(of: "它", with: "他")
        let people = "這些同事很熱心，他們都幫忙。"
        #expect(review(text, alt, before: people).edits.map(\.replacement) == ["他","他","他"])
        #expect(review(text, alt, before: people + "有新的系統。").edits.isEmpty)
        #expect(review(text, alt).edits.isEmpty)
        #expect(review("其實它常來", "其實他常來", before: people).edits.isEmpty)
    }

    @Test func twoCutsMustAgreeWithBothAnchors() {
        let replay = ContextReview.Replay(range: 2..<5, windows: [], left: "昨天", right: "完畢")
        let original = Array("昨天常回憶完畢")
        func choose(_ text: String) -> String? {
            let clips = ["昨天才回應完畢", text].map { Clip(start: 0, end: 7, text: $0) }
            return replay.confirmed(clips, original: original)?.replacement
        }
        #expect(choose("昨天才回應，完畢") == "才回應")
        #expect(choose("昨天才回憶完畢") == nil)
        #expect(choose("昨天才回應完成") == nil)
        #expect(choose("昨天才回應完畢昨天") == nil)
        #expect(choose("") == nil)
    }

    @Test func integratedContextDoesNotMoveTimesOrChangeStandardMode() async throws {
        let text = "先做量化再做職化分析。"
        let source = [Clip(start: 0, end: 24, text: text)]
        let apple = [TranscriptSegment(start: 0, end: 23, text: "先做量化再做詞化分析")]
        func run(_ compare: Bool) async throws -> [TimedWord] {
            let messages = Mutex<[String]>([])
            let result = try await PrecisionEngine(compare: compare, notice: { line in
                messages.withLock { $0.append(line) }
            })
                .combine(source, apple: apple, chooser: nil, recheck: { _ in [] }, onEvent: { _ in })
            let notices = messages.withLock { $0 }
            #expect(notices.contains("上下文核對另外重聽 0 段，修正 1 處。") == compare)
            return result.segments.flatMap(\.words)
        }
        let original = try await run(false)
        let changed = try await run(true)
        #expect(original.map(\.text).joined() == text)
        #expect(changed.map(\.text).joined() == "先做量化再做質化分析。")
        #expect(original.map(\.start) == changed.map(\.start))
        #expect(original.map(\.end) == changed.map(\.end))
    }
}

extension ContextReviewTests {
    @Test func onlyUseSupportedHomophonesFromThisRecording() {
        let evidence = ContextReview.Evidence(drafts: ["預算和發票", "那件事先說", "那件事情再談"])
        func corrected(_ text: String, _ apple: String, _ context: ContextReview.Evidence) -> [String] {
            let chunk = Clip(start: 0, end: 20, text: text)
            let words = [TimedWord(text: apple, start: 0, end: 20)]
            let aligned = PrecisionAlignment(chunk: chunk, apple: words)
            return ContextReview(aligned, before: "", chunk: chunk, duration: 20, evidence: context)
                .edits.map(\.replacement)
        }
        #expect(corrected("這次報障很慢", "這次報帳很慢", evidence) == ["帳"])
        #expect(corrected("這次報障很慢", "這次報賬很慢", evidence) == ["帳"])
        #expect(corrected("這次報障很慢", "這次報賬很慢", .init()) == [])
        #expect(corrected("這次報障很慢", "這次報帳很慢", .init(drafts: ["預算"])) == [])
        #expect(corrected("客服報障很慢", "客服報帳很慢", evidence) == [])
        #expect(corrected("這次報障很慢", "這次報章很慢", evidence) == [])
        #expect(corrected("原來那件是是好的", "原來那件事是好的", evidence) == ["事"])
        #expect(corrected("原來那件是是好的", "原來那件事是好的", .init()) == [])
        #expect(corrected("原來那件是好的", "原來那件事好的", evidence) == [])
    }

    @Test func preservesWordWidthsTimingAndUnclearUses() {
        let parts = ["請做記", "錄，這些記錄要", "留著。請紀錄下來。", "幫我帶簽收。"]
        let words = parts.enumerated().map { TimedWord(text: $1, start: Double($0), end: Double($0 + 1)) }
        let input = TranscriptSegment(start: 0, end: 4, text: parts.joined(), words: words)
        var lines = [input]
        TaiwanTranscriptSpelling.apply(to: &lines)
        let line = lines[0]
        #expect(line.text == "請做紀錄，這些紀錄要留著。請記錄下來。幫我代簽收。")
        #expect(line.words.map(\.text).joined() == line.text)
        #expect(line.words.map { $0.text.count } == parts.map { $0.count })
        #expect(line.words.map(\.start) == words.map(\.start))
        #expect(line.words.map(\.end) == words.map(\.end))
        #expect(line.id == input.id)
        TaiwanTranscriptSpelling.apply(to: &lines)
        #expect(lines == [line])
        for value in ["記錄下來", "幫他帶簽收單", "會議紀錄", "請做記錄片", "這些記錄音檔", "誰帶核准單"] {
            let original = TranscriptSegment(start: 0, end: 1, text: value,
                words: [TimedWord(text: value, start: 0, end: 1)])
            var sample = [original]
            TaiwanTranscriptSpelling.apply(to: &sample)
            #expect(sample == [original])
        }
    }
}
