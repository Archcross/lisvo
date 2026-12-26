import Foundation
import Testing
@testable import TranscriberCore

private struct Pick: SentenceChooser {
    let word: String
    func chooseSentence(from sentences: [String]) async throws -> Int? {
        sentences.firstIndex { $0.contains(word) }
    }
}

private struct Last: SentenceChooser {
    func chooseSentence(from sentences: [String]) async throws -> Int? { 1 }
}

private struct Failing: SentenceChooser {
    func chooseSentence(from sentences: [String]) async throws -> Int? { throw QwenError.recognition }
}

@Suite struct PrecisionTests {
    typealias Clip = QwenWorker.Chunk
    let qwen = Clip(start: 0, end: 6, text: "應該保障全力，才能安心。")
    let apple = [TimedWord(text: "應該保障權利", start: 0, end: 3),
                 TimedWord(text: "才能安心", start: 4, end: 6)]
    let engine = PrecisionEngine(compare: true, notice: { _ in })

    @Test func preservesLegacyMode() throws {
        #expect(try JSONDecoder().decode(EngineKind.self, from: Data("\"accurate\"".utf8)) == .accurate)
        #expect(EngineKind.accurate.displayName == "Whisper")
        #expect(EngineKind.precise.languages == [.zhTW])
        #expect(EngineKind.standard.languages == [.zhTW])
        #expect(!EngineKind.fast.languages.contains(.auto))
        #expect(EngineKind.accurate.languages.isEmpty)
        #expect(EngineKind.allCases.map(\.displayName) == ["快速", "標準", "精確"])
        #expect(EngineKind(mode: "accurate") == nil)
        #expect(EngineKind.restoredMode("accurate", fallback: .precise) == .fast)
        #expect(EngineKind.restoredMode(nil, fallback: .precise) == .precise)
        for mode in EngineKind.allCases {
            #expect(EngineKind(mode: mode.rawValue) == mode)
            #expect(EngineKind.restoredMode(mode.rawValue, fallback: .fast) == mode)
        }
    }

    @Test func ignoresPunctuationAndRequiresIndependentConfirmation() async throws {
        let alignment = PrecisionAlignment(chunk: qwen, apple: apple)
        #expect(alignment.alternatives.count == 1)
        let selected = try await alignment.reviewed(using: Pick(word: "權利"), before: "", after: "")
        #expect(selected == "應該保障權利，才能安心。")
        #expect(try await alignment.reviewed(using: Last(), before: "", after: "") == qwen.text)
        #expect(try await alignment.reviewed(using: Pick(word: "全力"), before: "", after: "") == qwen.text)
        let words = alignment.segments(selected).flatMap(\.words)
        #expect(words.map(\.text).joined() == selected)
        #expect(words.first?.start == 0)
        #expect(words.last?.end == 6)
        #expect(words.allSatisfy { $0.end >= $0.start })
        #expect(words.first { $0.text == "才" }?.start == 4)
        let turns = [SpeakerTurn(speaker: "甲", start: 0, end: 4), SpeakerTurn(speaker: "乙", start: 4, end: 6)]
        let result = SpeakerAssigner.assign(turns: turns, to: alignment.segments(selected))
        #expect(result.map(\.speaker) == ["甲", "乙"])
        #expect(result.map(\.text).joined() == selected)
    }

    @Test func keepsPunctuationNegationNumbersAndUnrelatedWords() {
        for (a,b) in [("三成","市場"),("沒有","擁有"),("50","60"),("AI","IT"),("全力","工作"),("能","不"),("全，力","權利")] {
            #expect(!PrecisionAlignment.allowed(a,b))
        }
        let other = [TimedWord(text: "應該保障全力才能安心", start: 0, end: 5)]
        #expect(PrecisionAlignment(chunk: qwen, apple: other).alternatives.isEmpty)
    }

    @Test func doesNotDuplicateAppleAtBoundary() {
        let shared = TimedWord(text: "好", start: 5.8, end: 6.2)
        let chunks = [qwen, Clip(start: 6, end: 10, text: "好")]
        #expect(PrecisionAlignment.partition([shared], by: chunks) == [[], [shared]])
        #expect(PrecisionAlignment.partition([shared], by: []).isEmpty)
    }

    @Test func preservesBaseWhenModelFailsOrIsUnavailable() async throws {
        let source = [TranscriptSegment(start: 0, end: 6, text: "應該保障權利才能安心", words: apple)]
        let fallback = try await engine.combine([qwen], apple: source, chooser: Failing(), onEvent: { _ in })
        #expect(fallback.segments.map(\.text).joined() == qwen.text)
        let unavailable = try await engine.combine([qwen], apple: source, chooser: nil, onEvent: { _ in })
        #expect(unavailable.segments.map(\.text).joined() == qwen.text)
        let missingApple = try await engine.combine([qwen], apple: [], chooser: nil, onEvent: { _ in })
        #expect(missingApple.segments.map(\.text).joined() == qwen.text)
    }

    @Test func recoversMissingChunkWithoutRepeatingRecognizedContent() async throws {
        let result = try await engine.combine([qwen, Clip(start: 6, end: 9, text: "")],
            apple: [TranscriptSegment(start: 6.1, end: 8, text: "謝謝。")], chooser: nil, onEvent: { _ in })
        #expect(result.segments.map(\.text).joined() == qwen.text + "謝謝。")
        #expect(result.segments.last?.start == 6.1)
        await #expect(throws: QwenError.empty) {
            try await engine.combine([], apple: [], chooser: nil, onEvent: { _ in })
        }
    }

    @Test func rejectsInvalidModel() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("abc".utf8).write(to: url)
        #expect(try QwenModel.verified(url, digest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        #expect(try !QwenModel.verified(url, digest: "tampered"))
    }
    @Test func punctuationStaysWithVoiceAcrossLongSilence() {
        let chunk = Clip(start: 0, end: 18, text: "好，謝謝。下次再聊！")
        let words = [TimedWord(text: "好", start: 4, end: 4.25),
                     TimedWord(text: "謝謝", start: 4.3, end: 5),
                     TimedWord(text: "下次再聊", start: 15, end: 17)]
        let aligned = PrecisionAlignment(chunk: chunk, apple: words).segments(chunk.text)
        #expect(aligned.map(\.text) == ["好，謝謝。", "下次再聊！"])
        #expect(aligned.first?.start == 4)
        #expect(aligned.first?.end == 5)
        #expect(aligned.last?.start == 15)
        #expect(aligned.last?.end == 17)
        #expect(aligned.flatMap(\.words).allSatisfy { $0.text.contains(where: \.isLetter) })
    }

    @Test func cancelledComparisonDoesNotSavePartialText() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await engine.combine([qwen], apple: [], chooser: nil, onEvent: { _ in })
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }
}
