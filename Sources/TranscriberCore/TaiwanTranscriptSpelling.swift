import Foundation

/// Orthography only. Run after recognition and review so these choices cannot
/// act as votes, change the word boundaries or affect the language model.
enum TaiwanTranscriptSpelling {
    static func apply(to segments: inout [TranscriptSegment]) {
        for i in segments.indices {
            let source = segments[i].text
            guard source.contains("哦") || source.contains("計劃") || source.contains("錄") || source.contains("帶"),
                  segments[i].words.map(\.text).joined() == source else { continue }
            let original = Array(source)
            var text = original
            for j in text.indices {
                if let correction = contextualSpelling(original, at: j) {
                    text[j] = correction
                } else if text[j] == "哦" {
                    // Preserve lexical uses such as 吟哦 and non-isolated syllables.
                    let left = j == 0 || text[j-1].isPunctuation || text[j-1].isWhitespace
                    let right = j+1 == text.count || text[j+1].isPunctuation || text[j+1].isWhitespace
                    if (left || right) && (j == 0 || text[j-1] != "吟") &&
                       (j == 0 || text[j-1] != "哦") && (j+1 == text.count || text[j+1] != "哦") {
                        text[j] = "喔"
                    }
                } else if text[j] == "劃", j > 0, text[j-1] == "計" {
                    text[j] = "畫"
                }
            }
            guard segments[i].words.reduce(0, { $0 + $1.text.count }) == text.count else { continue }
            var pos = 0
            for k in segments[i].words.indices {
                let end = pos + segments[i].words[k].text.count
                segments[i].words[k].text = String(text[pos..<end])
                pos = end
            }
            segments[i].text = String(text)
        }
    }

    // Examine the untouched text only. Keep ambiguous noun/verb uses unchanged.
    private static func contextualSpelling(_ text: [Character], at i: Int) -> Character? {
        let old = text[i]
        guard "記紀帶".contains(old), i + 1 < text.count else { return nil }
        let left = String(text[..<i].suffix(5))
        let right = String(text[(i+1)...].prefix(6))
        let new: Character
        if old == "記", right.hasPrefix("錄"),
           ["這些", "那些", "每筆", "這筆", "那筆", "一筆", "一份", "這份", "那份",
            "會議", "交易", "歷史", "出勤", "通話", "做", "作成", "創下", "打破"].contains(where: left.hasSuffix),
           !["錄音", "錄影", "錄製", "錄像", "錄入", "錄取", "錄得", "錄片", "錄者", "錄員"].contains(where: right.hasPrefix) {
            guard !left.hasSuffix("當做"), !left.hasSuffix("叫做") else { return nil }
            new = "紀"
        } else if old == "紀", ["會", "請", "要", "能", "幫忙", "負責"].contains(where: left.hasSuffix),
                  ["錄下來", "錄下去", "錄事實", "錄資料", "錄過程", "錄時間", "錄每", "錄到", "錄在"].contains(where: right.hasPrefix) {
            new = "記"
        } else if old == "帶", ["幫他", "幫她", "幫我", "幫你", "替他", "替她", "替我", "替你",
                                     "把他", "把她", "把它"].contains(where: left.hasSuffix),
                  ["核准", "簽核", "簽收", "審核"].contains(where: right.hasPrefix),
                  right.count == 2 || right.dropFirst(2).first?.isPunctuation == true {
            new = "代"
        } else {
            return nil
        }
        guard let lexicon = ChineseLexicon.shared,
              let sound = lexicon.unambiguousReadings(of: String(old)), sound.count == 1,
              sound == lexicon.unambiguousReadings(of: String(new)) else { return nil }
        return new
    }
}
