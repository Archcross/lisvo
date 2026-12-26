import Foundation
import Testing
@testable import TranscriberCore

private actor ScriptedSemanticJudge: SemanticJudge {
    var answers: [String]
    var requests: [String] = []
    init(_ answers: [String]) { self.answers = answers }
    func respond(_ instructions: String, to text: String, limit: Int) async throws -> String {
        requests.append(text)
        guard !answers.isEmpty else { throw CancellationError() }
        return answers.removeFirst()
    }
}

@Suite struct SemanticReviewTests {
    typealias Choice = SemanticReview.Choice
    private func line(_ text: String) -> TranscriptSegment {
        let w = text.enumerated().map { j,c in
            TimedWord(text: String(c), start: Double(j), end: Double(j+1))
        }
        return TranscriptSegment(start: 0, end: Double(text.count), text: text,
                                 speaker: "講者 1", words: w)
    }

    @Test func refusesToneChangesMissingReadingsAndUnequalLengths() throws {
        #expect(VerbatimGuard.permits("職涯", "植牙"))
        #expect(VerbatimGuard.permits("全力", "權利"))
        for (a,b) in [("人事","認識"),("件是","件事"),("沒有","有"),("有","沒有"),
                      ("嗯嗯","嗯"),("啊","呀"),("五十","十五"),("公司","公事"),
                      ("一。","一！"),("Joyce","Joye"),("同意","同意。"),("OK","好啊")] {
            #expect(!VerbatimGuard.permits(a,b))
        }
        let multiple = ChineseLexicon(wordsText: "ㄒㄧㄥˊ-ㄕˋ 行事 -3\nㄏㄤˊ-ㄕˋ 行事 -4\nㄒㄧㄥˊ-ㄕˋ 形式 -3", context: nil)
        #expect(!VerbatimGuard.permits("行事","形式",lexicon: multiple))
        #expect(!VerbatimGuard.permits("全力","權利",lexicon: nil))
        var s = line("人事")
        #expect(!SemanticReview.apply(Choice(segment: 0,offset: 0,original: "人事",alternative: "認識"),to:&s))
        #expect(!SemanticReview.apply(Choice(segment: 0,offset: .max,original: "職涯",alternative: "植牙"),to:&s))
        #expect(s.text == "人事")
    }

    @Test func modelCannotReturnProseOrNewSpelling() async throws {
        let answers = ["1。", "1 and 2", "2\n理由", "選1", "2 摘要", "0", " 2 "]
        let chooser = VerbatimChooser(judge: ScriptedSemanticJudge(answers))
        for _ in answers.dropLast() {
            #expect(try await chooser.chooseSentence(from: ["職涯","植牙"]) == nil)
        }
        #expect(try await chooser.chooseSentence(from: ["職涯","植牙"]) == 1)
    }

    @Test func strictSaveCannotCallPolisherOrSummarizer() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let source = "嗯，嗯，沒有，沒有啊。"
        let original = Transcript(sourceFileName: "原始.m4a", engine: .precise, language: .zhTW,
                                  detectedLanguage: nil, audioDuration: 20, processingSeconds: 0,
                                  speakerDetection: false, segments: [line(source)])
        let saved = try await TranscriptionPipeline.saveThenRefine(original, originalName: "原始",
            outputDirectory: base, started: Date(), polish: { _ in
                Issue.record("不可以呼叫潤飾"); return nil
            }, name: { _, _ in
                Issue.record("不可以呼叫摘要"); return ("摘要",nil)
            }, onEvent: { _ in })
        #expect(saved.baseName.hasSuffix("原始"))
        #expect(saved.transcript.polished == nil)
        #expect(saved.transcript.segments.first?.text == source)
        #expect(saved.files.allSatisfy { !$0.lastPathComponent.contains("潤飾") })
    }

    @Test func exactSelectionInBothOrdersOnly() async throws {
        let source = line("今天會談職涯規劃。")
        let item = Choice(segment: 0, offset: 4, original: "職涯", alternative: "植牙")
        for (answers, expected) in [(["2","1"],true),([" 2 ","2"],false),(["1"],false),
                                    (["2.請改寫"],false),(["2","或許 1"],false),([""],false)] {
            let judge = ScriptedSemanticJudge(answers)
            let decision = try await SemanticReview.select(item, in: [source], using: judge)
            #expect(decision == expected)
            let requests = await judge.requests
            #expect(requests.allSatisfy { !$0.contains("主題") && $0.contains("今天會談□規劃") })
            if requests.count == 2 {
                #expect(requests[0].contains("1. 職涯"))
                #expect(requests[1].contains("1. 植牙"))
            }
        }
    }

    @Test func equallySupportedWordsNeedSentenceConfirmation() async throws {
        let item = Choice(segment: 0, offset: 2, original: "全力", alternative: "權利", confirmSentence: true)
        for (answers, expected) in [(["2","1","2","1"],true),(["2","1","1"],false),(["2","1","2","2"],false)] {
            let judge = ScriptedSemanticJudge(answers)
            let decision = try await SemanticReview.select(item,in:[line("保障全力平等")],using:judge)
            #expect(decision == expected)
        }
    }

    @Test func rejectsEditsThatWouldBreakTimingOrOverwriteAnotherChange() {
        var segment = line("討論職涯發展。")
        let old = segment
        let item = Choice(segment: 0,offset: 2,original: "職涯",alternative: "植牙")
        #expect(SemanticReview.apply(item,to:&segment))
        #expect(segment.text == "討論植牙發展。")
        #expect(segment.words.map(\.text).joined() == segment.text)
        #expect(segment.words.map(\.start) == old.words.map(\.start))
        #expect(segment.words.map(\.end) == old.words.map(\.end))
        #expect(segment.id == old.id && segment.speaker == old.speaker)
        #expect(!SemanticReview.apply(item,to:&segment))
        var mismatch = old
        mismatch.words = []
        #expect(!SemanticReview.apply(item,to:&mismatch))
        var split = line("eX")
        split.words[1].text = "\u{301}"
        split.text = "é"
        let accent = Choice(segment: 0, offset: 0, original: "é", alternative: "e")
        #expect(!SemanticReview.apply(accent, to: &split))
        let longer = Choice(segment: 0,offset: 2,original: "植牙",alternative: "植牙門診")
        #expect(!SemanticReview.apply(longer,to:&segment))
    }

    @Test func onlyRecordedCandidatesCanEnterTranscript() async throws {
        let original = [line("這是植牙發展。"), line("談職涯。"),line("職涯規劃。")]
        let judge = ScriptedSemanticJudge(["2","1"])
        let result = try await SemanticReview.run(original,using:judge,status:{ _ in })
        #expect(result.segments.first?.text == "這是職涯發展。")
        #expect(result.changes.count == 1)
        #expect(await judge.requests.count == 2)
        #expect(!result.segments.map(\.text).joined().contains("工作規劃"))
    }

    @Test func leavesDatesNegationsAndNamesAlone() throws {
        let lexicon = try #require(ChineseLexicon.shared)
        let samples = [line("明天找植牙先生。"),line("我是植牙。"),line("七月二十日沒有上課。"),line("確實數據很好。")]
        let items = SemanticReview.candidates(samples,lexicon:lexicon)
        #expect(!items.contains { ["植牙","實數","七月","沒有"].contains($0.original) })
    }

    @Test func aFrequentWordCannotDisplaceAnUnrelatedVerb() throws {
        let lexicon = try #require(ChineseLexicon.shared)
        let lines = [line("同事會主動通知。"), line("主管通知主管，主管會知道。")]
        let items = SemanticReview.candidates(lines, lexicon: lexicon)
        #expect(!items.contains { $0.original == "主動" && $0.alternative == "主管" })
    }

    @Test func cancellationDoesNotPartiallyApplyEdits() async {
        let original = [line("討論植牙發展。"),line("談職涯。")]
        let judge = ScriptedSemanticJudge(["2"])
        await #expect(throws: CancellationError.self) {
            _ = try await SemanticReview.run(original,using:judge,status:{ _ in })
        }
        #expect(original[0].text == "討論植牙發展。")
    }
}
