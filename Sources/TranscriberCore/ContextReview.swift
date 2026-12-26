import Foundation

/// Context only breaks ties in the original, aligned transcript. Never learn
/// from edits or carry vocabulary across recordings.
struct ContextReview {
    typealias Edit = PrecisionAlignment.Alternative
    struct Replay {
        let range: Range<Int>
        let windows: [QwenWorker.Window]
        let left, right: String

        func confirmed(_ clips: [QwenWorker.Chunk], original: [Character]) -> Edit? {
            guard clips.count == 2, let lexicon = ChineseLexicon.shared else { return nil }
            let old = String(original[range])
            var agreed: String?
            for clip in clips {
                let line = clip.text.filter { $0.isLetter || $0.isNumber }
                let parts = line.components(separatedBy: left)
                guard parts.count == 2 else { return nil }
                let tail = parts[1]
                let term = String(tail.prefix(range.count))
                guard tail.dropFirst(range.count).hasPrefix(right),
                      PrecisionAlignment.safePair(old, term),
                      !term.contains(where: { "他她它我你您姓叫".contains($0) }),
                      lexicon.score(of: String(term.suffix(2))) != nil,
                      agreed == nil || agreed == term else { return nil }
                agreed = term
            }
            guard let agreed, zip(old, agreed).contains(where: { $0 == $1 }) else { return nil }
            return Edit(range: range, replacement: agreed)
        }
    }

    let edits: [Edit]
    let replay: Replay?

    // Words that are ambiguous in isolation. A topic cue and an independent
    // alternative with matching pronunciation must both be present.
    private static let senses: [(term: String, cues: [String])] = [
        ("質化", ["量化", "定量"]), ("定性", ["定量", "量化"]),
        ("官威", ["職位", "職級", "主管", "上司", "架子"]),
        ("手邊", ["在我", "在你", "在他", "在自己", "放在", "留在"]),
        ("帳號", ["登入", "密碼"]), ("權限", ["授權", "存取", "系統"]),
        ("時程", ["進度", "排程", "專案"]), ("履歷", ["應徵", "面試"]),
        ("利率", ["存款", "貸款", "利息"]), ("預算", ["編列", "經費"])
    ]

    private static func nearName(_ range: Range<Int>, in text: [Character]) -> Bool {
        let before = String(text[..<range.lowerBound].suffix(4))
        let after = String(text[range.upperBound...].prefix(4))
        return ["叫", "姓", "我是", "這位"].contains(where: before.hasSuffix) ||
            ["先生", "小姐", "同學", "老師", "主任", "經理"].contains(where: after.hasPrefix)
    }

    // Derived once from the raw Qwen chunks, never from suggested changes.
    struct Evidence {
        let expenses: Bool
        let recurringIssues: Set<String>

        init(drafts: [String] = []) {
            let cues = ["請款", "核銷", "發票", "收據", "預算", "報銷", "墊付", "費用"]
            expenses = cues.filter { cue in drafts.contains { $0.contains(cue) } }.count >= 2
            var counts = [String: Int]()
            for draft in drafts {
                let text = Array(draft)
                for i in text.indices where i >= 2 && text[i] == "事" && text[i-1] == "件" {
                    counts[String(text[(i-2)...i]), default: 0] += 1
                }
            }
            recurringIssues = Set(counts.filter { $0.value >= 2 }.keys)
        }

        func correction(_ gap: PrecisionReview.Difference, in text: [Character]) -> Edit? {
            let i = gap.span.lowerBound
            guard gap.span.count == 1, i > 0, i+1 < text.count else { return nil }
            let original = text[i]
            // Apple can return 賬 before the pipeline normalizes Taiwan glyphs.
            if original == "障", ["帳", "賬"].contains(gap.apple), text[i-1] == "報", expenses {
                let nearby = String(text[max(0,i-32)...min(text.count-1,i+32)])
                guard !["故障", "維修", "維護", "報修", "障礙", "斷線", "電信", "客服", "機房", "工單"].contains(where: nearby.contains),
                      VerbatimGuard.permits("報障", "報帳"),
                      VerbatimGuard.permits("報障", "報" + gap.apple) else { return nil }
                return Edit(range: gap.span, replacement: "帳")
            } else if original == "是", gap.apple == "事", text[i+1] == "是", i >= 2,
                      text[i-1] == "件", "這那幾一兩二三四五六七八九十".contains(text[i-2]),
                      recurringIssues.contains(String(text[(i-2)..<i]) + "事") {
                // Require a second 是 so the copula can never be removed.
                guard let lexicon = ChineseLexicon.shared,
                      let sound = lexicon.unambiguousReadings(of: "是"), sound.count == 1,
                      sound == lexicon.unambiguousReadings(of: "事") else { return nil }
            } else {
                return nil
            }
            return Edit(range: gap.span, replacement: gap.apple)
        }
    }

    init(_ alignment: PrecisionAlignment, before: String, chunk: QwenWorker.Chunk, duration: Double,
         evidence: Evidence = Evidence()) {
        var changes = [Edit](), check: Replay?
        let text = alignment.text
        let gaps = alignment.contextGaps
        let previous = String(before.filter(\.isLetter).suffix(48))
        let human = ["幾個人", "哪個人", "哪一位", "幾位", "同事", "學員", "同學", "員工", "受訪者"]
        let objects = ["系統", "產品", "軟體", "設備", "機器", "檔案", "網站", "平台", "功能"]
        let people = gaps.filter { $0.apple == "他" && String(text[$0.span]) == "它" }
        if people.count >= 3, previous.contains("他們"), human.contains(where: previous.contains),
           !objects.contains(where: (previous + chunk.text).contains) {
            for item in people where !text[item.span.upperBound...].starts(with: "們") {
                changes.append(Edit(range: item.span, replacement: "他"))
            }
        }
        for gap in gaps {
            let pos = gap.span.lowerBound
            guard !Self.nearName(gap.span, in: text) else { continue }

            if let change = evidence.correction(gap, in: text) {
                changes.append(change)
                continue
            }
            // A repeated obligation followed by its unfulfilled status, e.g.
            // 應繳未繳. Require both occurrences and a matching verb.
            if gap.span.count == 2, text[pos] == "因", pos+3 < text.count,
               text[pos+2] == "未", "繳交修付收報訓辦".contains(text[pos+1]) {
                let end = pos + (text[pos+3] == "完" ? 4 : 3)
                if end < text.count, text[end] == text[pos+1],
                   chunk.text.components(separatedBy: String(text[pos...end])).count >= 3,
                   Self.sameSound(gap.apple.first, "因") {
                    changes.append(Edit(range: pos..<(pos+1), replacement: "應"))
                }
            }
            if gap.span.count == 1, PrecisionAlignment.unprotected(String(text[gap.span])) {
                for entry in Self.senses {
                    let target = Array(entry.term)
                    for k in 0...1 where pos >= k && pos-k+2 <= text.count {
                        let span = (pos-k)..<(pos-k+2)
                        let other = 1 - k
                        guard text[span.lowerBound + other] == target[other],
                              !Self.nearName(span, in: text),
                              Self.sameSound(text[pos], target[k]),
                              Self.sameSound(gap.apple.first, target[k], allowInitial: true),
                              ChineseLexicon.shared?.score(of: String(text[span])) == nil else { continue }
                        let nearby = String(text[..<span.lowerBound].suffix(entry.term == "手邊" ? 4 : 90))
                        guard entry.cues.contains(where: nearby.contains),
                              !(entry.term == "官威" && chunk.text.contains("微博")),
                              !(entry.term == "手邊" && ["編織", "毛線", "手工", "竹編"].contains(where: chunk.text.contains))
                        else { continue }
                        changes.append(Edit(range: span, replacement: entry.term))
                    }
                }
            }
            // When two disagreeing characters straddle a compound, include
            // its other half. Ask for two differently cut readings, with no prompt.
            guard gap.span.count == 2, duration > 14, check == nil,
                  pos+2 < text.count, let lexicon = ChineseLexicon.shared,
                  lexicon.score(of: String(text[gap.span])) == nil,
                  lexicon.score(of: String(text[(pos+1)...(pos+2)])) != nil else { continue }
            let range = pos..<(pos+3)
            let old = String(text[range])
            guard !Self.nearName(range, in: text),
                  !old.contains(where: { "他她它我你您姓叫".contains($0) }),
                  PrecisionAlignment.unprotected(old) else { continue }
            let left = String(text[..<pos].filter { $0.isLetter || $0.isNumber }.suffix(2))
            let right = String(text[range.upperBound...].filter { $0.isLetter || $0.isNumber }.prefix(2))
            guard left.count == 2, right.count == 2 else { continue }
            let length = chunk.end - chunk.start
            guard length > 0 else { continue }
            let step = length / max(2, ceil(length/5))
            let cut = floor((gap.center-chunk.start)/step)
            let windows = [cut-1, cut].map { index in
                let t = chunk.start + step * index
                return QwenWorker.Window(start: max(0,t-1.5), end: min(duration,t+step+1.5))
            }
            guard windows[0].end >= gap.center+1, windows[1].start <= gap.center-1,
                  windows[0].start != windows[1].start else { continue }
            check = Replay(range: range, windows: windows, left: left, right: right)
        }
        edits = changes
        replay = check
    }

    private static func sameSound(_ a: Character?, _ b: Character, allowInitial: Bool = false) -> Bool {
        guard let a, let lexicon = ChineseLexicon.shared else { return false }
        let original = lexicon.readings(ofCharacter: a)
        let wanted = lexicon.readings(ofCharacter: b)
        return original.contains { left in
            wanted.contains { right in
                let distance = PrecisionReview.Candidate.distance(left, right)
                return distance == 0 || (allowInitial && distance == 1)
            }
        }
    }
}
