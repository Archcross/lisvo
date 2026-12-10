import Foundation
import FoundationModels

/// 中文潤飾的口頭禪規則。不用 AI，只做兩件不會改變句意的事：
/// - 單獨成句、或前後都是標點的「嗯」「呃」刪掉；
/// - 同一個字連續三次以上（口吃、重複）收成一個。笑聲（哈、呵、嘻、嘿）不收；
///   本身是疊字詞的（謝謝、剛剛）收成兩個。
/// 「啊」「那個」「就是」常有實際意思（語氣、指稱、解釋），不動。
public enum FillerCleanup {
    static let fillerCharacters: Set<Character> = ["嗯", "呃"]
    static let laughCharacters: Set<Character> = ["哈", "呵", "嘻", "嘿"]
    /// 斷開句子的標點。引號、括號不算：「他說『嗯』」裡的嗯是被引用的字，不是口頭禪。
    static let breakCharacters: Set<Character> = Set("，。？！、：；…—～,.?!:;")
    static let sentenceEndCharacters: Set<Character> = Set("。？！?!")
    /// 疊字詞在字庫裡至少要這麼常用，連續重複時才留兩個字（謝謝 -4.1 留兩個，對對 -5.3 收成一個）。
    static let reduplicatedWordScore = -5.0
    static let minimumRepeat = 3

    /// 一刪一收的紀錄，給命令列量測用：context 是改動處前後幾個字，改動的部分用方括號標出。
    public struct Edit: Sendable, Equatable {
        public let context: String
    }

    /// 整段只有「嗯」「呃」（可夾標點與空白）。
    public static func isFillerOnly(_ text: String) -> Bool {
        var hasFiller = false
        for character in text {
            if fillerCharacters.contains(character) { hasFiller = true; continue }
            if breakCharacters.contains(character) || character.isWhitespace { continue }
            return false
        }
        return hasFiller
    }

    public static func clean(_ text: String, lexicon: ChineseLexicon?) -> (text: String, edits: [Edit]) {
        var edits: [Edit] = []
        let collapsed = collapsingRepeats(Array(text), lexicon: lexicon, edits: &edits)
        let result = removingIsolatedFillers(collapsed, edits: &edits)
        return (String(result), edits)
    }

    static func collapsingRepeats(_ characters: [Character], lexicon: ChineseLexicon?, edits: inout [Edit]) -> [Character] {
        var result: [Character] = []
        var index = 0
        while index < characters.count {
            let character = characters[index]
            var end = index + 1
            while end < characters.count, characters[end] == character { end += 1 }
            let count = end - index
            let isHan = character.unicodeScalars.allSatisfy { $0.properties.isIdeographic }
            if count >= minimumRepeat, isHan, !laughCharacters.contains(character) {
                let doubled = String([character, character])
                let keep = (lexicon?.score(of: doubled) ?? -.infinity) >= reduplicatedWordScore ? 2 : 1
                result.append(contentsOf: Array(repeating: character, count: keep))
                edits.append(Edit(context: snippet(characters, index..<end, replacement: String(repeating: character, count: keep))))
            } else {
                result.append(contentsOf: characters[index..<end])
            }
            index = end
        }
        return result
    }

    /// 文字切成「句子＋後面的標點」，只由嗯、呃組成的句子刪掉。
    /// 被刪的句子後面是句號、問號時，前一句的逗號升級成它，句子結尾不會變成逗號。
    static func removingIsolatedFillers(_ characters: [Character], edits: inout [Edit]) -> [Character] {
        struct Piece { var body: [Character]; var delimiter: [Character] }
        var pieces: [Piece] = []
        var current = Piece(body: [], delimiter: [])
        for character in characters {
            let isBreak = breakCharacters.contains(character) || character.isWhitespace
            if isBreak {
                current.delimiter.append(character)
            } else {
                if !current.delimiter.isEmpty {
                    pieces.append(current)
                    current = Piece(body: [], delimiter: [])
                }
                current.body.append(character)
            }
        }
        pieces.append(current)

        var kept: [Piece] = []
        var offset = 0
        for piece in pieces {
            defer { offset += piece.body.count + piece.delimiter.count }
            let isFiller = !piece.body.isEmpty && piece.body.allSatisfy { fillerCharacters.contains($0) }
            guard isFiller else {
                kept.append(piece)
                continue
            }
            edits.append(Edit(context: snippet(characters, offset..<(offset + piece.body.count + piece.delimiter.count), replacement: "")))
            guard let last = kept.indices.last, !kept[last].body.isEmpty else { continue }
            let previousEndsSentence = kept[last].delimiter.contains { sentenceEndCharacters.contains($0) }
            if piece.delimiter.contains(where: { sentenceEndCharacters.contains($0) }) {
                kept[last].delimiter = piece.delimiter
            } else if piece.delimiter.isEmpty, !previousEndsSentence {
                // 段落以口頭禪結尾：前一句後面的逗號也拿掉，不留一個懸空的逗號。
                kept[last].delimiter = []
            }
        }
        return kept.flatMap { $0.body + $0.delimiter }
    }

    static func snippet(_ characters: [Character], _ range: Range<Int>, replacement: String) -> String {
        let before = String(characters[max(0, range.lowerBound - 6)..<range.lowerBound])
        let after = String(characters[range.upperBound..<min(characters.count, range.upperBound + 6)])
        return before + "[" + String(characters[range]) + "→" + replacement + "]" + after
    }
}

/// 中文補標點：模型只加標點，程式檢查拿掉標點與空白後，字和原文完全相同才採用。
/// 模型若順手改字、刪字或補字，這一段整段丟掉、保留原文。
public enum PunctuationRestorer {
    /// 原文已經有標點的段落不送模型：每這麼多字少於一個標點才補。
    /// 實測精準模式每千字約 106 個標點（約 9 字一個），快速模式約 30 個（約 33 字一個）。
    static let sparsePunctuationCharacters = 15
    /// 少於這個字數的片段不補。
    static let minimumLength = 8
    /// 一次送進模型的字數上限。越長，模型越容易漏字或改字，整段被丟掉的機會越大。
    static let maximumPieceLength = 160

    public struct Record: Sendable {
        public let input: String
        public let output: String?
        public let accepted: Bool
    }

    /// 只留字母與數字（漢字也算字母），標點、符號、空白都拿掉。
    static func skeleton(_ text: String) -> [Character] {
        text.filter { $0.isLetter || $0.isNumber }.map { $0 }
    }

    static func isSparse(_ text: String) -> Bool {
        let letters = skeleton(text).count
        guard letters >= minimumLength else { return false }
        let marks = text.filter { FillerCleanup.breakCharacters.contains($0) }.count
        return marks * sparsePunctuationCharacters < letters
    }

    /// 模型輸出通過檢查才回傳；否則回傳 nil。
    /// 通過時只取模型加的標點，插回原文：字、空白都照原文，模型拿掉的原有標點也保留。
    static func accepted(_ output: String, for input: String) -> String? {
        let original = gaps(of: input), model = gaps(of: output.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !original.letters.isEmpty, original.letters == model.letters else { return nil }
        var result = ""
        for index in original.gaps.indices {
            // 只收斷句標點；引號、括號、符號不收（模型偶爾把整段包進引號）。
            let added = model.gaps[index].filter { FillerCleanup.breakCharacters.contains($0) }
            // 原文這裡沒有標點、模型加了才用模型的；原文已有標點就照原文。
            let hasMark = original.gaps[index].contains { !$0.isWhitespace }
            result += hasMark || added.isEmpty ? original.gaps[index] : String(added)
            if index < original.letters.count { result.append(original.letters[index]) }
        }
        return TextCleanup.tidy(result, chinese: true)
    }

    /// 文字拆成字母數字與它們之間的間隔：gaps[i] 是第 i 個字前面的標點與空白，最後一個是結尾的。
    static func gaps(of text: String) -> (letters: [Character], gaps: [String]) {
        var letters: [Character] = []
        var gaps: [String] = [""]
        for character in text {
            if character.isLetter || character.isNumber {
                letters.append(character)
                gaps.append("")
            } else {
                gaps[gaps.count - 1].append(character)
            }
        }
        return (letters, gaps)
    }

    /// 長段落在句尾、標點或詞的邊界切成小段。回傳每段的範圍。
    static func pieces(of characters: [Character], lexicon: ChineseLexicon?) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0
        while characters.count - start > maximumPieceLength {
            let limit = start + maximumPieceLength
            let window = (start + maximumPieceLength / 2)..<limit
            var cut = window.reversed().first { sentenceEnd(characters[$0 - 1]) }
                ?? window.reversed().first { isBreak(characters[$0 - 1]) }
            if cut == nil, let lexicon {
                let ends = ChineseHomophoneCandidates.readings(of: Array(characters[start..<limit]), lexicon: lexicon).wordEnds
                cut = ends.map { start + $0 }.last { window.contains($0) }
            }
            let end = cut ?? limit
            result.append(start..<end)
            start = end
        }
        if start < characters.count { result.append(start..<characters.count) }
        return result
    }

    private static func sentenceEnd(_ character: Character) -> Bool { FillerCleanup.sentenceEndCharacters.contains(character) }
    private static func isBreak(_ character: Character) -> Bool {
        FillerCleanup.breakCharacters.contains(character) || character.isWhitespace
    }

    public static func restore(
        in text: String, lexicon: ChineseLexicon?, adder: any PunctuationAdder,
        onRecord: (@Sendable (Record) -> Void)? = nil
    ) async throws -> String {
        guard isSparse(text) else { return text }
        let characters = Array(text)
        var output = ""
        for range in pieces(of: characters, lexicon: lexicon) {
            try Task.checkCancellation()
            let piece = String(characters[range])
            guard isSparse(piece) else {
                output += piece
                continue
            }
            let raw = try? await adder.addPunctuation(to: piece)
            let result = raw.flatMap { accepted($0, for: piece) }
            onRecord?(Record(input: piece, output: raw, accepted: result != nil))
            output += result ?? piece
        }
        return output
    }
}

/// 幫一段文字加標點（正式版用 Mac 內建模型，測試用假的）。
public protocol PunctuationAdder: Sendable {
    /// 回傳模型的原始輸出；無法處理時回傳 nil。檢查由 PunctuationRestorer 做。
    func addPunctuation(to text: String) async throws -> String?
}

/// 用 Mac 內建的 Foundation Models 補標點。裝置端小模型會照抄提示裡的範例，所以提示不放範例句。
public struct ApplePunctuationAdder: PunctuationAdder {
    static let instructions = """
        使用者會給你一段語音辨識的中文逐字稿，標點很少。請在適當的位置加上全形標點符號。
        不可增加、刪除、更改或調換任何字，英文與數字照原樣保留。只輸出加好標點的文字，不要任何說明。
        """

    public init() {}

    public func addPunctuation(to text: String) async throws -> String? {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard model.availability == .available else { return nil }
        let session = LanguageModelSession(model: model, instructions: Instructions(Self.instructions))
        let options = GenerationOptions(samplingMode: .greedy, temperature: 0, maximumResponseTokens: text.count * 2 + 40)
        let response = try await session.respond(to: Prompt(text), options: options)
        return response.content
    }
}
