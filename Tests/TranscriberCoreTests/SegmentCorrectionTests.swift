import Foundation
import Testing
@testable import TranscriberCore

@Suite struct SegmentCorrectionTests {
    private func segment(_ parts: [String], speaker: String? = "講者 1", start: Double = 0) -> TranscriptSegment {
        let words = parts.enumerated().map { TimedWord(text: $1, start: start + Double($0), end: start + Double($0) + 1) }
        return TranscriptSegment(start: start, end: start + Double(parts.count), text: parts.joined(), speaker: speaker, words: words)
    }

    private func transcript(_ segments: [TranscriptSegment], polished: [PolishedParagraph]? = nil) -> Transcript {
        Transcript(sourceFileName: "a.wav", engine: .precise, language: .zhTW, detectedLanguage: nil, audioDuration: 60,
                   processingSeconds: 1, speakerDetection: true, segments: segments, polished: polished)
    }

    @Test(arguments: [
        ("檔案放到布蘭上面。", "檔案放到Blender上面。", "Blender"),
        ("先給諾拉看過。", "先給Nora看過。", "Nora"),
        ("先給 Norra 看過", "先給 Nora 看過", "Nora"),
        ("用 Pythn 寫", "用 Python 寫", "Python"),
        ("用 python 寫", "用 Python 寫", "Python"),
    ])
    func suggestsCorrectedTerm(old: String, new: String, term: String) {
        #expect(SegmentCorrection.suggestedTerm(from: old, to: new) == term)
    }

    @Test func expandsPartialChineseChangeToWholeWord() throws {
        let term = try #require(SegmentCorrection.suggestedTerm(from: "我們要辦教育訓煉", to: "我們要辦教育訓練"))
        #expect(term.count >= 2 && term.contains("練") && "教育訓練".contains(term))
    }

    @Test(arguments: [
        ("好，我知道了", "好。我知道了"),          // 只改標點
        ("我們明天開會", "我們明天早上開會"),       // 補漏字
        ("我們明天再開會", "我們明天開會"),         // 刪字
        ("一樣的內容", "一樣的內容"),
        ("這句話整個聽錯了", "先看，再討論"),        // 整句重寫，含標點
    ])
    func doesNotSuggestOtherEdits(old: String, new: String) {
        #expect(SegmentCorrection.suggestedTerm(from: old, to: new) == nil)
    }

    @Test func keepsTimingOfUnchangedWords() throws {
        let line = segment(["放", "到", "雪", "點", "上"])
        let fixed = try #require(transcript([line]).correctingSegment(line.id, to: "放到Blender上")).segments[0]
        #expect(fixed.words == [
            TimedWord(text: "放", start: 0, end: 1), TimedWord(text: "到", start: 1, end: 2),
            TimedWord(text: "Blender", start: 2, end: 4), TimedWord(text: "上", start: 4, end: 5),
        ])
        #expect(fixed.id == line.id && fixed.start == line.start && fixed.end == line.end && fixed.speaker == line.speaker)
    }

    @Test(arguments: ["甲放到布蘭上", "放到布蘭上了", "放到布上", "放到這布蘭上", "完全不同的一句", "放", "到布蘭上"])
    func wordsAlwaysMatchText(new: String) throws {
        let line = segment(["放", "到", "布蘭", "上"])
        let fixed = try #require(transcript([line]).correctingSegment(line.id, to: new)).segments[0]
        #expect(fixed.text == new)
        #expect(fixed.words.map(\.text).joined() == new)
        #expect(fixed.words.first?.start == 0 || new == "到布蘭上")
        #expect(zip(fixed.words, fixed.words.dropFirst()).allSatisfy { $0.end <= $1.start })
    }

    @Test func rejectsEmptyAndUnknownAndFlattensNewlines() throws {
        let line = segment(["你", "好"])
        let source = transcript([line])
        #expect(source.correctingSegment(line.id, to: " \n ") == nil)
        #expect(source.correctingSegment(UUID(), to: "你好") == nil)
        #expect(try #require(source.correctingSegment(line.id, to: "你\n好 ")).segments[0].text == "你 好")
    }

    @Test func correctionUpdatesEveryExportedFileIncludingPolished() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("correct-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let line = segment(["檔案", "放到", "布蘭", "上"]), other = segment(["好"], speaker: "講者 2", start: 10)
        let polished = [PolishedParagraph(start: 0, end: 4, speaker: "講者 1", original: line.text, polished: "請把檔案放到布蘭上。", didPolish: true)]
        var result = try PipelineResult(saving: transcript([line, other], polished: polished), to: folder)
        #expect(result.files.count == 7)
        #expect(try result.correctSegment(line.id, to: "檔案放到Blender上").isEmpty)
        for file in result.files {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(text.contains("Blender") && !text.contains("布蘭"), "\(file.lastPathComponent)")
        }
        // 改完還能改講者，反過來也可以。
        #expect(try result.renameSpeakers(["講者 1": "小明"]).isEmpty)
        #expect(try result.correctSegment(other.id, to: "好的").isEmpty)
        #expect(result.transcript.segments.map(\.text) == ["檔案放到Blender上", "好的"])
        #expect(result.transcript.segments[0].speaker == "小明")
    }

    @Test func correctionProtectsFilesEditedElsewhere() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("protect-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let line = segment(["你", "好"])
        var result = try PipelineResult(saving: transcript([line]), to: folder)
        try "我改過的內容".write(to: result.files[0], atomically: true, encoding: .utf8)
        #expect(try result.correctSegment(line.id, to: "您好") == [result.files[0].lastPathComponent])
        #expect(try String(contentsOf: result.files[0], encoding: .utf8) == "我改過的內容")
        #expect(try String(contentsOf: result.files[1], encoding: .utf8).contains("您好"))
        try FileManager.default.removeItem(at: folder)
        #expect(try result.correctSegment(line.id, to: "大家好").count == result.files.count)
        #expect(result.transcript.segments[0].text == "您好")
    }

    @Test func newTermsGoFirstWithoutDuplicates() throws {
        #expect(Vocabulary.adding("Blender", to: "") == "Blender")
        #expect(Vocabulary.adding("Blender", to: "諾拉、blender\n山湖居") == "Blender\n諾拉\n山湖居")
        #expect(Vocabulary.adding("好", to: "諾拉") == nil)
        #expect(Vocabulary.adding("甲乙、丙丁", to: "") == nil)
        let full = (0..<60).map { "term\($0)x" }.joined(separator: "\n")
        let terms = Vocabulary(try #require(Vocabulary.adding("最新的詞", to: full))).terms
        #expect(terms.count == Vocabulary.limit && terms.first == "最新的詞")
    }
}
