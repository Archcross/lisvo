import Foundation

/// 只放行有字庫依據的等長同音詞。音調是讀音的一部分，不能用近音代替。
enum VerbatimGuard {
    static func permits(_ original: String, _ candidate: String,
                        lexicon: ChineseLexicon? = .shared) -> Bool {
        guard let lexicon, PrecisionAlignment.safePair(original, candidate),
              let left = lexicon.unambiguousReadings(of: original),
              let right = lexicon.unambiguousReadings(of: candidate),
              left.count == original.count, left == right else { return false }
        let fixed = "「」啊呀欸耶喔哦唉哎吧咧喂呃嘛喲啦呢嗯哼哈嗎喔唷囉嘿噢喏噓呵他她它你我您誰的了著過得地"
        return zip(original, candidate).allSatisfy { a, b in
            a == b || (!fixed.contains(a) && !fixed.contains(b))
        }
    }
}

/// 只讀取單一選項，拒絕帶有多餘文字的回答。
struct VerbatimChooser: SentenceChooser {
    let judge: any SemanticJudge
    func chooseSentence(from sentences: [String]) async throws -> Int? {
        guard sentences.count == 2 else { return nil }
        let input = "1. " + sentences[0] + "\n2. " + sentences[1]
        let reply = try await judge.respond(SemanticReview.choiceInstruction, to: input, limit: 4)
        switch reply.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "1": return 0
        case "2": return 1
        default: return nil
        }
    }
}
