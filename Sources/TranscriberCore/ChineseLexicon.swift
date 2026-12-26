import Foundation

/// 中文字庫：詞、讀音（注音）與詞頻分數，加上「前一個詞後面接這個詞」的機率。
///
/// 資料來自知音注音輸入法（ArchCross Attune），原樣複製，來源與授權見 Resources/Lexicon/README.md。
/// - data.txt：每行「讀音 詞 分數」，讀音以「-」分隔每個字，分數是 log10 機率（越接近 0 越常用）。
///   依讀音的位元組順序排序；開頭是「#」註解與「_」開頭的輸入法控制項，這裡略過。
/// - data-context.txt：每行「前詞 後詞 分數」，機率是 10^(-分數/100)。依前兩欄排序，用二分搜尋查，不整份讀進字典。
///
/// 載入要零點幾秒，所以整個 App 共用一份，第一次用到時才載入。
public final class ChineseLexicon: Sendable {
    public struct Entry: Sendable, Hashable {
        public let word: String
        public let score: Double
    }

    /// 讀音 → 這個讀音的詞，分數由高到低。
    private let wordsByReading: [String: [Entry]]
    /// 詞 → 分數最高的讀音與分數。多音字由整個詞的讀音決定（「一隻」的「隻」讀 ㄓ）。
    private let bestReadingByWord: [String: (reading: String, score: Double)]
    /// 單字 → 所有讀音，分數由高到低。字單獨成詞時無法從詞決定破音字的讀音，要知道還有哪些讀法。
    private let readingsByCharacter: [String: [String]]
    private let ambiguous: Set<String>
    private let context: Data?
    /// 詞庫裡最長的詞有幾個字，限制查詢範圍用。
    public let maximumWordLength: Int

    public static let shared: ChineseLexicon? = {
        guard let folder = Bundle.module.url(forResource: "Lexicon", withExtension: nil) else { return nil }
        return try? ChineseLexicon(
            words: folder.appendingPathComponent("data.txt"),
            context: folder.appendingPathComponent("data-context.txt")
        )
    }()

    public convenience init(words: URL, context: URL?) throws {
        let wordData = try Data(contentsOf: words)
        let contextData = try context.map { try Data(contentsOf: $0, options: .alwaysMapped) }
        self.init(wordsText: String(decoding: wordData, as: UTF8.self), context: contextData)
    }

    /// 測試用：直接給字庫內容。context 必須依前兩欄的位元組順序排序。
    public init(wordsText: String, context: Data?) {
        var byReading: [String: [Entry]] = [:]
        var byWord: [String: (reading: String, score: Double)] = [:]
        var byCharacter: [String: [(reading: String, score: Double)]] = [:]
        var multiple = Set<String>()
        var longest = 1
        for line in wordsText.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let first = line.first, first != "#", first != "_" else { continue }
            let fields = line.split(separator: " ")
            guard fields.count == 3, let score = Double(fields[2]) else { continue }
            let reading = String(fields[0])
            let word = String(fields[1])
            byReading[reading, default: []].append(Entry(word: word, score: score))
            if word.count == 1 { byCharacter[word, default: []].append((reading, score)) }
            if let existing = byWord[word] {
                if existing.reading != reading { multiple.insert(word) }
                if existing.score >= score { continue }
            }
            byWord[word] = (reading, score)
            longest = max(longest, word.count)
        }
        for key in byReading.keys {
            byReading[key]?.sort { $0.score > $1.score }
        }
        ambiguous = multiple
        wordsByReading = byReading
        bestReadingByWord = byWord
        readingsByCharacter = byCharacter.mapValues { $0.sorted { $0.score > $1.score }.map(\.reading) }
        self.context = context
        maximumWordLength = longest
    }

    /// 這個詞在字庫裡的最高分數；不在字庫回傳 nil。
    public func score(of word: String) -> Double? {
        bestReadingByWord[word]?.score
    }

    /// 這個詞分數最高的讀音，每個字一個。
    public func readings(of word: String) -> [String]? {
        bestReadingByWord[word].map { $0.reading.split(separator: "-").map(String.init) }
    }

    /// 優先用整詞確定破音字。沒有整詞讀音時，每個字都必須只有一種讀法。
    func unambiguousReadings(of word: String) -> [String]? {
        guard !ambiguous.contains(word) else { return nil }
        if let exact = readings(of: word) { return exact }
        var result: [String] = []
        for c in word {
            let options = readings(ofCharacter: c)
            guard options.count == 1 else { return nil }
            result.append(options[0])
        }
        return result
    }

    /// 這個字的所有讀音，分數由高到低。
    public func readings(ofCharacter character: Character) -> [String] {
        readingsByCharacter[String(character)] ?? []
    }

    /// 讀音（以「-」連接每個字）對應的詞，分數由高到低。
    public func words(forReading key: String) -> [Entry] {
        wordsByReading[key] ?? []
    }

    public func hasWords(forReading key: String) -> Bool {
        wordsByReading[key] != nil
    }

    public var hasContext: Bool { context != nil }

    /// 前一個詞後面接這個詞的機率；沒有收錄回傳 0。
    public func contextProbability(previous: String, current: String) -> Double {
        guard let context, !previous.isEmpty, !current.isEmpty else { return 0 }
        let key = Array((previous + " " + current + " ").utf8)
        return context.withUnsafeBytes { raw -> Double in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard let row = Self.findRow(startingWith: key, in: bytes) else { return 0 }
            var value = 0
            var index = row + key.count
            var hasDigit = false
            while index < bytes.count, bytes[index] != 0x0A {
                let byte = bytes[index]
                guard byte >= 0x30, byte <= 0x39 else { return 0 }
                value = value * 10 + Int(byte - 0x30)
                hasDigit = true
                index += 1
            }
            return hasDigit ? pow(10, Double(value) / -100) : 0
        }
    }

    /// 在依位元組排序的文字檔裡，二分搜尋以 key 開頭的那一行，回傳行首位置。
    private static func findRow(startingWith key: [UInt8], in bytes: UnsafeBufferPointer<UInt8>) -> Int? {
        func lineStart(_ position: Int) -> Int {
            var index = position
            while index > 0, bytes[index - 1] != 0x0A { index -= 1 }
            return index
        }
        /// 比較該行開頭與 key：-1 行比較小、0 相同開頭、1 行比較大。
        func compare(lineAt start: Int) -> Int {
            var offset = 0
            while offset < key.count {
                let index = start + offset
                guard index < bytes.count, bytes[index] != 0x0A else { return -1 }
                if bytes[index] != key[offset] { return bytes[index] < key[offset] ? -1 : 1 }
                offset += 1
            }
            return 0
        }
        var low = 0
        var high = bytes.count
        while low < high {
            let start = lineStart((low + high) / 2)
            switch compare(lineAt: start) {
            case 0: return start
            case -1:
                var next = start
                while next < bytes.count, bytes[next] != 0x0A { next += 1 }
                low = next + 1
            default:
                high = start
            }
        }
        return nil
    }
}
