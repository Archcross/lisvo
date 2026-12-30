import Foundation
import FoundationModels

public enum PolisherAvailability: Sendable, Equatable {
    case available
    case unavailable(String)
}

/// AI 潤飾：用 Mac 內建的 Foundation Models（Apple Intelligence 的本機模型）修錯字。
///
/// 以「同一位講者連續的一段話」為單位分批處理，結果另存，原文與時間軸不變。
/// - 中文（台灣）：模型不改寫文字。依序做三件事：
///   1. 同音字：程式用字庫依讀音列出讀音相同或相近的整句（ChineseHomophoneCandidates），
///      模型只回答哪一句最通順，字庫排名第一的句子要模型正反兩次都選中才改。
///   2. 補標點：標點很少的段落請模型只加標點，只在模型輸出和原文字相同的片段裡插入它加的標點（PunctuationRestorer）。
///   3. 口頭禪：用規則刪單獨的「嗯」「呃」（問句後的保留）、收重複字（FillerCleanup）。
///   自由改寫會把口語改成書面語、補上原文沒有的字，而使用者常點逐字稿聽原句對照。
/// - 其他語言：整段交給模型修錯字、補標點、刪贅字（polishFreeform）。小模型一次能讀的文字量有限，
///   太長的段落按句子切開，每批用新的對話；模型輸出長度差太多時視為改壞了，保留原文。
public enum Polisher {
    /// 每批送進模型的最多字數。上下文要同時容納指示、原文與輸出。
    static let maxCharactersPerChunk = 600
    /// 輸出長度和原文的比例超出這個範圍就不採用。刪贅字會變短，但不該短到一半以下。
    static let acceptableLengthRatio = 0.5...1.3

    public static func availability(for language: TranscriptionLanguage, detectedLanguage: String?) -> PolisherAvailability {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            break
        case .unavailable(.appleIntelligenceNotEnabled):
            return .unavailable("Apple Intelligence 沒有開啟。")
        case .unavailable(.deviceNotEligible):
            return .unavailable("這台 Mac 不支援 Apple Intelligence。")
        case .unavailable(.modelNotReady):
            return .unavailable("Apple Intelligence 模型還在下載。")
        case .unavailable:
            return .unavailable("Apple Intelligence 目前無法使用。")
        }
        if let locale = polishLocale(language: language, detectedLanguage: detectedLanguage),
           !model.supportsLocale(locale) {
            return .unavailable("Mac 內建 AI 不支援這個語言的潤飾。")
        }
        return .available
    }

    static func polishLocale(language: TranscriptionLanguage, detectedLanguage: String?) -> Locale? {
        if language == .zhTW { return Locale(identifier: "zh-Hant-TW") }
        if language == .yue { return Locale(identifier: "zh-Hant-HK") }
        if let id = language.appleLocaleIdentifier { return Locale(identifier: id) }
        if let detectedLanguage { return Locale(identifier: detectedLanguage) }
        return nil
    }

    static func instructions(chinese: Bool) -> String {
        if chinese {
            return """
            你是逐字稿校對員。使用者會給你一段會議或訪談的語音辨識結果。
            請只做以下修正：改正明顯的同音錯字、補上全形標點、刪除「嗯」「呃」「那個」「就是」等無意義的口頭禪與重複字。
            不可改變原意，不可摘要，不可增加原文沒有的內容，不可回答或評論內容。
            一律使用台灣繁體中文。只輸出修正後的文字，不要加任何說明或引號。
            """
        }
        return """
        You proofread speech-recognition transcripts. Fix obvious recognition errors, add punctuation, \
        and remove filler words and stutters. Do not change the meaning, summarize, add content, or reply to the text. \
        Keep the original language. Output only the corrected text, with no notes or quotes.
        """
    }

    struct Chunk {
        var speaker: String?
        var start: Double
        var end: Double
        var text: String
        /// 組成這一批的各句原文。
        var parts: [String]
    }

    /// 同一位講者連續的句子合成一批，超過字數上限就在句子邊界切開。
    static func chunks(from segments: [TranscriptSegment], separator: String) -> [Chunk] {
        var result: [Chunk] = []
        for segment in segments {
            if let last = result.indices.last,
               result[last].speaker == segment.speaker,
               result[last].text.count + segment.text.count <= maxCharactersPerChunk {
                result[last].text += separator + segment.text
                result[last].parts.append(segment.text)
                result[last].end = segment.end
            } else {
                result.append(Chunk(speaker: segment.speaker, start: segment.start, end: segment.end, text: segment.text, parts: [segment.text]))
            }
        }
        return result
    }

    public static func polish(
        _ transcript: Transcript,
        onEvent: @escaping @Sendable (EngineEvent) -> Void
    ) async throws -> [PolishedParagraph] {
        // 字庫是台灣華語。粵語的用字與讀音不同（「係」「隻」在粵語是對的），仍用自由改寫。
        if transcript.language == .zhTW, let lexicon = ChineseLexicon.shared {
            return try await polishBySelection(
                transcript, lexicon: lexicon, chooser: AppleSentenceChooser(), punctuator: ApplePunctuationAdder(), onEvent: onEvent)
        }
        return try await polishFreeform(transcript, onEvent: onEvent)
    }

    /// 舊做法：整段交給模型自由改寫。中文（台灣）以外的語言用這個。
    public static func polishFreeform(
        _ transcript: Transcript,
        onEvent: @escaping @Sendable (EngineEvent) -> Void
    ) async throws -> [PolishedParagraph] {
        let chinese = TextCleanup.isChinese(language: transcript.language, detectedLanguage: transcript.detectedLanguage)
        let separator = Exporter.separator(for: transcript)
        let pieces = chunks(from: transcript.segments, separator: separator)
        let instructionText = instructions(chinese: chinese)

        onEvent(.status("AI 潤飾"))
        var paragraphs: [PolishedParagraph] = []
        for (index, chunk) in pieces.enumerated() {
            try Task.checkCancellation()
            let polishedText = await polishChunk(chunk.text, instructions: instructionText, toTraditional: chinese)
            paragraphs.append(PolishedParagraph(
                start: chunk.start,
                end: chunk.end,
                speaker: chunk.speaker,
                original: chunk.text,
                polished: polishedText ?? chunk.text,
                didPolish: polishedText != nil
            ))
            onEvent(.progress(Double(index + 1) / Double(pieces.count)))
        }
        return paragraphs
    }

    /// 失敗（模型拒絕、超出長度、輸出不合理）時回傳 nil，由呼叫端保留原文。
    static func polishChunk(_ text: String, instructions: String, toTraditional: Bool) async -> String? {
        let session = LanguageModelSession(instructions: instructions)
        do {
            let response = try await session.respond(
                to: text,
                options: GenerationOptions(temperature: 0.2)
            )
            var output = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            output = output.trimmingCharacters(in: CharacterSet(charactersIn: "「」\"“”"))
            if toTraditional { output = TextCleanup.toTraditional(output) }
            guard !output.isEmpty else { return nil }
            let ratio = Double(output.count) / Double(max(1, text.count))
            guard acceptableLengthRatio.contains(ratio) else { return nil }
            return output
        } catch {
            return nil
        }
    }

    // MARK: 中文：字庫列句、模型只挑

    /// 中文段落裡一次交給字庫排名的漢字數上限。辨識結果常常一長串不加標點，太長的串在詞的邊界切開，
    /// 模型比較短的句子也比較準。
    static let maximumClauseLength = 32
    /// 每句前面附上的前文字數，讓模型知道上下文。前文在每個選項都一樣，模型不會因此偏向某一句。
    static let precedingContextLength = 12
    /// 少於這個字數的句子不改。太短的片段字庫與模型都看不出前後文，實測改壞的比例較高。
    static let minimumClauseLength = 4

    /// 一句的挑選經過，給命令列量測用。
    public struct SelectionRecord: Sendable {
        public let original: String
        public let sentences: [String]
        public let first: String?
        public let second: String?
        public let applied: String?
    }

    public static func polishBySelection(
        _ transcript: Transcript,
        lexicon: ChineseLexicon,
        chooser: any SentenceChooser,
        punctuator: (any PunctuationAdder)? = nil,
        onRecord: (@Sendable (SelectionRecord) -> Void)? = nil,
        onPunctuation: (@Sendable (PunctuationRestorer.Record) -> Void)? = nil,
        onFiller: (@Sendable (FillerCleanup.Edit) -> Void)? = nil,
        onEvent: @escaping @Sendable (EngineEvent) -> Void
    ) async throws -> [PolishedParagraph] {
        let separator = Exporter.separator(for: transcript)
        let pieces = chunks(from: transcript.segments, separator: separator)
        onEvent(.status("AI 潤飾"))
        var paragraphs: [PolishedParagraph] = []
        // 前一句（可能是上一位講者說的）的原文，用來判斷「嗯」是不是在回答問題。
        var previousPart = ""
        for (index, chunk) in pieces.enumerated() {
            try Task.checkCancellation()
            let chunkFollowsQuestion = FillerCleanup.endsWithQuestion(previousPart)
            // 整句只有「嗯」「呃」的先拿掉（單獨成句）；句子之間沒有分隔符號，接起來後就看不出它是單獨一句。
            // 前一句是問句時保留，這時的「嗯」常是回答。
            var kept: [String] = []
            for part in chunk.parts {
                if FillerCleanup.isFillerOnly(part), !FillerCleanup.endsWithQuestion(previousPart) {
                    onFiller?(FillerCleanup.Edit(context: "[\(part)→]（整句）"))
                } else {
                    kept.append(part)
                }
                previousPart = part
            }
            var polished = try await correctHomophones(
                in: kept.joined(separator: separator), lexicon: lexicon, chooser: chooser, onRecord: onRecord)
            if let punctuator {
                polished = try await PunctuationRestorer.restore(
                    in: polished, lexicon: lexicon, adder: punctuator, onRecord: onPunctuation)
            }
            let cleaned = FillerCleanup.clean(polished, lexicon: lexicon, afterQuestion: chunkFollowsQuestion)
            cleaned.edits.forEach { onFiller?($0) }
            polished = cleaned.text
            paragraphs.append(PolishedParagraph(
                start: chunk.start,
                end: chunk.end,
                speaker: chunk.speaker,
                original: chunk.text,
                polished: polished,
                didPolish: true
            ))
            onEvent(.progress(Double(index + 1) / Double(pieces.count)))
        }
        return paragraphs
    }

    /// 逐句挑字，回傳修正後的文字。字數不變，只換讀音相同或相近的字。
    public static func correctHomophones(
        in text: String, lexicon: ChineseLexicon, chooser: any SentenceChooser,
        onRecord: (@Sendable (SelectionRecord) -> Void)? = nil
    ) async throws -> String {
        var characters = Array(text)
        for clause in clauses(in: characters, lexicon: lexicon) where clause.count >= minimumClauseLength {
            try Task.checkCancellation()
            let original = String(characters[clause])
            let sentences = ChineseHomophoneCandidates.selectableSentences(for: original, lexicon: lexicon)
            // 只有字庫排名第一的句子不是原句、而且換上的是常用詞時，才請模型確認。
            // 實測模型自己挑的句子（字庫排名不是第一）改壞的比改對的多；字庫與模型兩邊都同意才改。
            guard let top = sentences.first, top != original,
                  ChineseHomophoneCandidates.newWordsAreCommon(top, original: original, lexicon: lexicon)
            else { continue }
            let context = String(characters[max(0, clause.lowerBound - precedingContextLength)..<clause.lowerBound])
            func choose(_ options: [String]) async -> String? {
                // 模型偶爾拒答或出錯，這一句就當作沒有選，不影響其他句。
                guard let index = try? await chooser.chooseSentence(from: options.map { context + $0 }) else { return nil }
                return options[index]
            }
            // 模型偏好固定位置的選項，因此以相反順序再問一次。
            let first = await choose(sentences)
            let second = await choose(sentences.reversed())
            let decision = ChineseHomophoneCandidates.decide(original: original, first: first, second: second)
            let applied = decision == top
            onRecord?(SelectionRecord(
                original: original, sentences: sentences, first: first, second: second, applied: applied ? decision : nil))
            guard applied else { continue }
            characters.replaceSubrange(clause, with: Array(decision))
        }
        return String(characters)
    }

    /// 連續的漢字切成一句句；超過長度上限的在詞的邊界切開。少於兩個字的不處理。
    static func clauses(in characters: [Character], lexicon: ChineseLexicon) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        var start: Int?
        for index in characters.indices {
            let isHan = characters[index].unicodeScalars.allSatisfy { $0.properties.isIdeographic }
            if isHan, start == nil { start = index }
            if !isHan, let runStart = start {
                runs.append(runStart..<index)
                start = nil
            }
        }
        if let start { runs.append(start..<characters.count) }

        var result: [Range<Int>] = []
        for run in runs where run.count >= 2 {
            guard run.count > maximumClauseLength else {
                result.append(run)
                continue
            }
            let ends = ChineseHomophoneCandidates.readings(of: Array(characters[run]), lexicon: lexicon).wordEnds
            var pieceStart = 0
            var lastEnd = 0
            for end in ends {
                if end - pieceStart > maximumClauseLength, lastEnd > pieceStart {
                    result.append((run.lowerBound + pieceStart)..<(run.lowerBound + lastEnd))
                    pieceStart = lastEnd
                }
                lastEnd = end
            }
            if run.count - pieceStart >= 2 { result.append((run.lowerBound + pieceStart)..<run.upperBound) }
        }
        return result
    }
}

/// 從讀音相近的句子中挑出最通順的一句（正式版用 Mac 內建模型，測試用假的）。
public protocol SentenceChooser: Sendable {
    /// 回傳選中的索引；無法判斷時回傳 nil。
    func chooseSentence(from sentences: [String]) async throws -> Int?
}

/// 用 Mac 內建的 Foundation Models 挑句子。做法與提示照知音：只問「哪一句最通順」，只回答編號。
/// 裝置端小模型會照抄提示裡的範例句，所以提示不放任何範例。
public struct AppleSentenceChooser: SentenceChooser {
    static let instructions = "以下句子讀音相近，選出語意最通順的一句。只回答編號。"

    public init() {}

    public func chooseSentence(from sentences: [String]) async throws -> Int? {
        guard sentences.count > 1 else { return nil }
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard model.availability == .available else { return nil }
        let session = LanguageModelSession(model: model, instructions: Instructions(Self.instructions))
        let list = sentences.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        // 舊名稱 sampling 在 Xcode 26 和 27 都能編譯；新名稱 samplingMode 只有 Xcode 27 認得。
        let options = GenerationOptions(sampling: .greedy, temperature: 0, maximumResponseTokens: 4)
        let response = try await session.respond(to: Prompt(list), options: options)
        return Self.parseSelection(response.content, count: sentences.count)
    }

    static func parseSelection(_ raw: String, count: Int) -> Int? {
        let digits = raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix { $0.isASCII && $0.isNumber }
        guard let number = Int(digits), (1...count).contains(number) else { return nil }
        return number - 1
    }
}
