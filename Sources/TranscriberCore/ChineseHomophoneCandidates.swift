import Foundation

/// 第二層中文校正的候選句：依讀音列出讀音相同或相近的整句，用字庫與前後詞搭配排名。
///
/// 做法搬自知音注音輸入法（ArchCross Attune）的 `aiSentenceCandidatesForReadings`（KeyHandler.mm）與
/// `HomophoneCandidateSelection`。差別在讀音的來源：知音用使用者實際按的注音，這裡由字庫反查辨識結果的讀音；
/// 「讀音相近」也從鍵盤上按錯鍵改成語音辨識常聽錯的音（聲調、捲舌與否、ㄣ／ㄥ等）。
public enum ChineseHomophoneCandidates {
    // MARK: 讀音

    /// 一個詞最多幾個字。查詢時也用它限制範圍。
    static let maximumWordLength = 6
    /// 字庫查不到的字（罕用字、日文假名等）當成固定不動的字，組句時給這個分數，讓整句仍排得出來。
    static let unknownCharacterScore = -10.0

    /// 用字庫替一串漢字分詞，回傳每個字的讀音與分詞邊界。多音字的讀音由它所在的詞決定（「銀行」的「行」讀 ㄏㄤˊ）。
    /// 字庫沒收的字讀音是空字串。
    public static func readings(of characters: [Character], lexicon: ChineseLexicon) -> (readings: [String], wordEnds: [Int]) {
        let count = characters.count
        guard count > 0 else { return ([], []) }
        var best = [Double](repeating: -.infinity, count: count + 1)
        var previous = [Int](repeating: -1, count: count + 1)
        best[0] = 0
        for end in 1...count {
            for length in 1...min(maximumWordLength, end) {
                let start = end - length
                guard best[start] > -.infinity else { continue }
                let word = String(characters[start..<end])
                let score: Double
                if let found = lexicon.score(of: word) {
                    score = found
                } else if length == 1 {
                    score = unknownCharacterScore
                } else {
                    continue
                }
                if best[start] + score > best[end] {
                    best[end] = best[start] + score
                    previous[end] = start
                }
            }
        }
        var readings = [String](repeating: "", count: count)
        var ends: [Int] = []
        var end = count
        while end > 0 {
            let start = previous[end]
            ends.append(end)
            let word = String(characters[start..<end])
            if let wordReadings = lexicon.readings(of: word), wordReadings.count == end - start {
                for (offset, reading) in wordReadings.enumerated() { readings[start + offset] = reading }
            }
            end = start
        }
        return (readings, ends.reversed())
    }

    static let tones: [String] = ["", "ˊ", "ˇ", "ˋ", "˙"]
    /// 語音辨識常混淆的音：捲舌與不捲舌、ㄈ／ㄏ、ㄋ／ㄌ、前後鼻音。不含鍵盤相鄰鍵，那是打字才有的錯。
    static let confusablePairs: [(Character, Character)] = [
        ("ㄓ", "ㄗ"), ("ㄔ", "ㄘ"), ("ㄕ", "ㄙ"), ("ㄈ", "ㄏ"), ("ㄋ", "ㄌ"), ("ㄣ", "ㄥ"), ("ㄢ", "ㄤ"),
    ]

    /// 可能被聽成這個讀音的其他讀音：只差聲調，或只差一組易混淆的音。字庫沒有的讀音排除。
    public static func similarReadings(to reading: String, lexicon: ChineseLexicon) -> [String] {
        guard !reading.isEmpty else { return [] }
        let tone = reading.last.map(String.init).flatMap { tones.contains($0) ? $0 : nil } ?? ""
        let base = tone.isEmpty ? reading : String(reading.dropLast())
        var variants = tones.map { base + $0 }
        for (index, symbol) in base.enumerated() {
            for (a, b) in confusablePairs where symbol == a || symbol == b {
                var characters = Array(base)
                characters[index] = symbol == a ? b : a
                variants.append(String(characters) + tone)
            }
        }
        var seen: Set<String> = [reading]
        return variants.filter { seen.insert($0).inserted && lexicon.hasWords(forReading: $0) }
    }

    // MARK: 整句排名（搬自知音 KeyHandler.mm 的 aiSentenceCandidatesForReadings，常數與理由照原樣保留）

    static let beamWidth = 60
    static let edgesPerLength = 24
    static let singleCharacterCandidates = 12
    static let wordCandidates = 6
    static let similarWordCandidates = 3
    /// 假設聽錯一個音要付的代價。沒有聽錯的句子因此不會輕易被換掉。
    static let similarReadingPenalty = 2.0
    /// 讀音相近的詞分數上限。常用字幾乎任何讀音都有，不設上限，讀音相近的句子會被它們佔滿。
    static let similarWordScoreCeiling = -4.0
    /// 比原句差太多的句子不列入。模型偶爾會挑中它們，但知音實測幾乎都是把對的字改錯。
    static let maximumScoreLoss = 1.6

    private struct Edge {
        let score: Double
        let word: String
        let changesReading: Bool
    }

    private struct State {
        let score: Double
        let text: String
        let changesReading: Bool
        /// 最後一個詞，用來查它後面常接什麼。句首與固定不動的字之後為空。
        let lastWord: String?
    }

    /// 依讀音列出可能的整句，分數由高到低，最多 limit 句。readings 為空字串的位置固定用原字。
    /// - similar：可能聽錯成這個讀音的讀音，要付聽錯的代價，一句最多一個。
    /// - alternatives：破音字的其他讀法。讀音是程式猜的、不是聽錯，所以不付代價。
    public static func rankedSentences(
        readings: [String], values: [Character], similar: [[String]], alternatives: [[String]]? = nil,
        limit: Int, lexicon: ChineseLexicon
    ) -> [String] {
        let count = readings.count
        let alternatives = alternatives ?? Array(repeating: [], count: count)
        guard count > 0, limit > 0, values.count == count, similar.count == count, alternatives.count == count
        else { return [] }
        let hasContext = lexicon.hasContext

        var beams = [[State]](repeating: [], count: count + 1)
        beams[0] = [State(score: 0, text: "", changesReading: false, lastWord: nil)]
        func keepBest(_ states: [State], width: Int) -> [State] {
            let sorted = states.sorted { $0.score != $1.score ? $0.score > $1.score : $0.text < $1.text }
            var seen: Set<String> = []
            var kept: [State] = []
            for state in sorted {
                if kept.count >= width { break }
                if seen.insert((state.changesReading ? "1" : "0") + state.text).inserted { kept.append(state) }
            }
            return kept
        }

        for start in 0..<count {
            beams[start] = keepBest(beams[start], width: beamWidth)
            if beams[start].isEmpty { continue }
            if readings[start].isEmpty {
                for state in beams[start] {
                    beams[start + 1].append(State(
                        score: state.score, text: state.text + String(values[start]),
                        changesReading: state.changesReading, lastWord: nil))
                }
                continue
            }

            for length in 1...maximumWordLength where start + length <= count {
                if readings[start + length - 1].isEmpty { break }
                var edges: [Edge] = []
                func addWords(changedIndex: Int, changedReading: String?, isMishearing: Bool = true) {
                    let key = (start..<(start + length)).map { index in
                        if let changedReading, index == changedIndex { return changedReading }
                        return readings[index]
                    }.joined(separator: "-")
                    let entries = lexicon.words(forReading: key)
                    guard !entries.isEmpty else { return }
                    let changed = changedReading != nil && isMishearing
                    var remaining = changed ? similarWordCandidates
                        : length == 1 ? singleCharacterCandidates : wordCandidates
                    for entry in entries where remaining > 0 && entry.word.count == length {
                        let score = changed
                            ? min(entry.score, similarWordScoreCeiling) - similarReadingPenalty
                            : entry.score
                        edges.append(Edge(score: score, word: entry.word, changesReading: changed))
                        remaining -= 1
                    }
                }
                addWords(changedIndex: start, changedReading: nil)
                // 單字幾乎任何讀音都有字可填，只有能組成詞時才採信聽錯音的假設。
                if length >= 2 {
                    for index in start..<(start + length) {
                        for reading in similar[index] { addWords(changedIndex: index, changedReading: reading) }
                        for reading in alternatives[index] {
                            addWords(changedIndex: index, changedReading: reading, isMishearing: false)
                        }
                    }
                }
                edges.sort { $0.score > $1.score }
                if edges.count > edgesPerLength { edges.removeLast(edges.count - edgesPerLength) }

                for edge in edges {
                    // 許多候選句的最後一個詞相同，同一組搭配只查一次。
                    var scoresAfterWord: [String: Double] = [:]
                    for state in beams[start] {
                        // 一句最多假設聽錯一個音。放寬到兩個只會增加雜訊。
                        if edge.changesReading && state.changesReading { continue }
                        var score = edge.score
                        if hasContext {
                            let previous = state.lastWord ?? ""
                            if let cached = scoresAfterWord[previous] {
                                score = cached
                            } else {
                                // 聽錯音的代價同樣套用在搭配機率上。
                                let penalty = edge.changesReading ? similarReadingPenalty : 0
                                let probability = lexicon.contextProbability(previous: previous, current: edge.word)
                                score = log10(pow(10, edge.score) + probability * pow(10, -penalty))
                                scoresAfterWord[previous] = score
                            }
                        }
                        beams[start + length].append(State(
                            score: state.score + score, text: state.text + edge.word,
                            changesReading: state.changesReading || edge.changesReading, lastWord: edge.word))
                    }
                }
            }
        }

        let finals = keepBest(beams[count], width: beamWidth * 2)
        let originalText = String(values)
        let minimumScore = finals.first { $0.text == originalText }.map { $0.score - maximumScoreLoss } ?? -.infinity
        var result: [String] = []
        for state in finals {
            if state.score < minimumScore { break }
            if !result.contains(state.text) { result.append(state.text) }
            if result.count >= limit { break }
        }
        return result
    }

    // MARK: 整理給模型挑的句子（搬自知音 HomophoneCandidateSelection）

    /// 交給模型挑選的句數上限，包含原句。
    static let maximumSentences = 8
    /// 向字庫索取的句數。排除不可套用的句子後才取前幾名。
    static let searchLimit = 40
    /// 自動套用時最多改動的字數。逐字稿沒有人在旁邊確認，超過就不改。
    static let maximumChanges = 3

    /// 兩種寫法都通用，或單看句子無法判斷的字。一律沿用辨識結果原本的字。
    private static let interchangeable: [Character: Character] = {
        let groups = [
            "畫劃画", "台檯臺", "念唸", "記紀", "週周", "裡裏", "占佔", "杯盃", "游遊", "布佈", "才纔",
            "秘祕", "污汙", "群羣", "床牀", "搜蒐", "煙菸", "證証", "只祇", "吃喫", "著着", "峰峯",
            "線綫", "註注", "什甚", "他她它牠祂", "你妳",
        ]
        return groups.reduce(into: [:]) { result, group in
            for character in group { result[character] = group.first }
        }
    }()

    /// 不可改成的寫法，反向的更正仍然有效。「重作」「界面」是並存的寫法，其餘是簡體用字，但字庫仍需要它們（里長、皇后、風采、于小姐）。
    private static let rejectedReplacements: [Character: Character] = [
        "做": "作", "介": "界", "裡": "里", "後": "后", "採": "采", "於": "于",
    ]

    /// 語氣詞、助詞、代名詞與常用虛詞。口語逐字稿裡它們常單獨出現、前後又常是聽錯的字，
    /// 模型容易把它們換成能和鄰字湊成詞的實詞（例如語氣詞「呃」被換成同音的「惡」、「在」被換成「再」），
    /// 所以牽涉到它們的改動一律不做。「和」不列入：它常是「核」「合」聽錯（和銷 → 核銷）。
    static let functionWords: Set<Character> = Set(
        "的得地了著過嗎呢吧啊阿呀哦喔噢欸誒耶嘛啦囉喲吼齁唷呃嗯哼哈是在再有就都也還又那哪這個跟與及或而但你妳我他她它們不沒要會能很太")
    /// 原句的字已經組成這個分數以上的詞時不改。常用詞被換成另一個常用詞，多半是模型挑錯
    /// （例如「暴增」-5.37 被換成「爆增」）；罕用詞才可能是聽錯。
    static let commonWordScore = -6.0

    private static func fold(_ character: Character) -> Character {
        interchangeable[character] ?? character
    }

    private static func isSameForm(_ original: Character, _ replacement: Character) -> Bool {
        fold(original) == fold(replacement) || rejectedReplacements[original] == replacement
    }

    /// 等長的句子若只是換成通用寫法，沿用原本的字。
    static func restoringOriginalForms(in text: String, original: String) -> String {
        guard text.count == original.count else { return text }
        return String(zip(original, text).map { isSameForm($0, $1) ? $0 : $1 })
    }

    /// 這個改動夠小嗎：字數不變、改動不超過 maximumChanges 個字、不牽涉虛詞。
    static func isApplicable(_ text: String, original: String) -> Bool {
        guard text.count == original.count else { return false }
        let changes = zip(original, text).filter { $0 != $1 }
        return !changes.isEmpty && changes.count <= maximumChanges
            && !changes.contains { functionWords.contains($0) || functionWords.contains($1) }
    }

    /// 換上的字和鄰字組成的詞，在字庫裡至少要這麼常用。字庫沒收的行業用語，常被模型換成同音的罕用詞。
    /// 在 17 份真實會議逐字稿上量：門檻 -5.0 時改對 39 處、改壞 2 處；
    /// 放寬到 -6.1 能多修「稽核」「法遵」這類業務用語（改對 89 處），但改壞也增加到 10 處。
    static let minimumNewWordScore = -5.0

    /// 換上的每個字，和鄰字組成的詞（2～4 字）裡分數最高的那個，夠不夠常用。
    static func newWordsAreCommon(_ text: String, original: String, lexicon: ChineseLexicon) -> Bool {
        let before = Array(original)
        let after = Array(text)
        guard before.count == after.count else { return false }
        for index in after.indices where before[index] != after[index] {
            var best = -Double.infinity
            for length in 2...4 {
                for start in (index - length + 1)...index where start >= 0 && start + length <= after.count {
                    if let score = lexicon.score(of: String(after[start..<(start + length)])) { best = max(best, score) }
                }
            }
            if best < minimumNewWordScore { return false }
        }
        return true
    }

    /// 改動看得出是聽錯的痕跡嗎：被換掉的字在原句沒有組成常用詞（落單或只組成罕用詞），
    /// 換上的字在新句子裡和鄰字組成了詞。單字換單字（「是」換「事」）沒有字庫的證據，不改。
    static func formsWordsWhereOriginalDidNot(_ text: String, original: String, lexicon: ChineseLexicon) -> Bool {
        let before = Array(original)
        let after = Array(text)
        guard before.count == after.count else { return false }
        func words(_ characters: [Character]) -> [Range<Int>] {
            var start = 0
            return readings(of: characters, lexicon: lexicon).wordEnds.map { end in
                defer { start = end }
                return start..<end
            }
        }
        let originalWords = words(before)
        let newWords = words(after)
        for index in before.indices where before[index] != after[index] {
            guard let old = originalWords.first(where: { $0.contains(index) }),
                  let new = newWords.first(where: { $0.contains(index) }),
                  new.count >= 2
            else { return false }
            if old.count >= 2, let score = lexicon.score(of: String(before[old])), score > commonWordScore {
                return false
            }
        }
        return true
    }

    /// 把通用寫法還原為原字，只差通用寫法的句子保留排名最前的一句；原句一定在選項內。
    /// 只有原句一句時回傳空陣列，代表不用問模型。
    static func sentences(original: String, ranked: [String], isApplicable: (String) -> Bool) -> [String] {
        var result: [String] = []
        var containsOriginal = false
        var foldedSentences: Set<String> = []
        for candidate in ranked {
            guard candidate.count == original.count else { continue }
            let restored = restoringOriginalForms(in: candidate, original: original)
            if restored == original {
                if !containsOriginal {
                    containsOriginal = true
                    result.append(restored)
                }
            } else if !foldedSentences.contains(String(restored.map(fold))), isApplicable(restored) {
                foldedSentences.insert(String(restored.map(fold)))
                result.append(restored)
            }
            if result.count == maximumSentences { break }
        }
        if !containsOriginal {
            // 原句一定要在選項內，模型才能表示不需要修改。
            if result.count == maximumSentences { result.removeLast() }
            result.append(original)
        }
        return result.count > 1 ? result : []
    }

    /// 一句漢字要給模型挑的句子；不需要問模型時回傳空陣列。
    public static func selectableSentences(for text: String, lexicon: ChineseLexicon) -> [String] {
        let characters = Array(text)
        let (readings, wordEnds) = readings(of: characters, lexicon: lexicon)
        guard readings.contains(where: { !$0.isEmpty }) else { return [] }
        let similar = readings.map { similarReadings(to: $0, lexicon: lexicon) }
        // 單獨成詞的破音字，讀音是猜的（「和」在台灣常讀 ㄏㄢˋ，說話的人可能讀 ㄏㄜˊ），其他讀法也要列。
        var alternatives = [[String]](repeating: [], count: characters.count)
        var wordStart = 0
        for end in wordEnds {
            if end - wordStart == 1, !readings[wordStart].isEmpty {
                alternatives[wordStart] = lexicon.readings(ofCharacter: characters[wordStart])
                    .filter { $0 != readings[wordStart] }
            }
            wordStart = end
        }
        let ranked = rankedSentences(
            readings: readings, values: characters, similar: similar, alternatives: alternatives,
            limit: searchLimit, lexicon: lexicon)
        return sentences(original: text, ranked: ranked) { candidate in
            isApplicable(candidate, original: text)
                && formsWordsWhereOriginalDidNot(candidate, original: text, lexicon: lexicon)
        }
    }

    // MARK: 投票

    /// 正反兩種順序各問一次，兩次都選中同一個非原句的句子才改。
    ///
    /// 知音另有一條規則：兩次都不選原句、其中一次又是字庫排名第一的句子，也算數。那裡的改動會先標示給使用者確認；
    /// 逐字稿沒有人確認，偏好固定位置的模型又會讓那條規則幾乎總是套用字庫第一名，所以這裡只採兩次一致。
    public static func decide(original: String, first: String?, second: String?) -> String {
        guard let first, first == second else { return original }
        return first
    }
}
