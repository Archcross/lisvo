import Foundation
import TranscriberCore

/// 對已經轉好的逐字稿 JSON 重跑中文校正，用來量改了哪些字、花多久。不改原檔，結果印在終端機。
///   transcriber-cli 逐字稿.json --recheck forms     第一層：字形修正
///   transcriber-cli 逐字稿.json --recheck polish    新版 AI 潤飾：同音字挑選、補標點、口頭禪規則
///   transcriber-cli 逐字稿.json --recheck freeform  舊版的自由重寫潤飾，量時間對照用
func runRecheck(file: URL, mode: String) async throws {
    let data = try Data(contentsOf: file)
    var transcript = try JSONDecoder().decode(Transcript.self, from: data)
    if transcript.engine == .precise && mode != "forms" { throw CocoaError(.featureUnsupported) }
    let started = Date()
    switch mode {
    case "forms":
        let lexiconStarted = Date()
        guard let lexicon = ChineseLexicon.shared else { throw RecheckError.noLexicon }
        print(String(format: "載入字庫 %.2f 秒", Date().timeIntervalSince(lexiconStarted)))
        let correctionStarted = Date()
        var count = 0
        for segment in transcript.segments {
            let result = ChineseFormCorrector.corrections(in: segment.text, lexicon: lexicon)
            guard !result.changes.isEmpty else { continue }
            count += result.changes.count
            let characters = Array(segment.text)
            for change in result.changes {
                let before = String(characters[max(0, change.offset - 4)..<change.offset])
                let after = String(characters[(change.offset + 1)..<min(characters.count, change.offset + 5)])
                print("改字\t\(change.original)→\(change.replacement)\t\(before)[\(change.original)]\(after)")
            }
        }
        print(String(format: "共改 %d 處，校正 %.2f 秒，%d 句 %d 字", count, Date().timeIntervalSince(correctionStarted),
                     transcript.segments.count, transcript.segments.reduce(0) { $0 + $1.text.count }))
    case "polish", "freeform":
        transcript.segments = transcript.segments.map { segment in
            var copy = segment
            copy.text = ChineseFormCorrector.correct(segment.text)
            return copy
        }
        let chooser = CountingChooser(base: AppleSentenceChooser(), verbose: ProcessInfo.processInfo.environment["RECHECK_VERBOSE"] != nil)
        let paragraphs: [PolishedParagraph]
        if mode == "polish" {
            guard let lexicon = ChineseLexicon.shared else { throw RecheckError.noLexicon }
            let punctuation = Atomic((asked: 0, exact: 0, rescued: 0))
            paragraphs = try await Polisher.polishBySelection(
                transcript, lexicon: lexicon, chooser: chooser, punctuator: ApplePunctuationAdder(),
                onRecord: { record in
                // 每句一行：原句、選項數、正序選的、反序選的、套用的（沒套用留空）。
                // 名次：原句與套用的句子在字庫排名中的位置（0 起算）。
                let rank = { (text: String?) in text.flatMap { record.sentences.firstIndex(of: $0) }.map(String.init) ?? "-" }
                print(["紀錄", record.original, String(record.sentences.count), record.first ?? "無", record.second ?? "無",
                       record.applied ?? "", rank(record.original), rank(record.applied)].joined(separator: "\t"))
                },
                onPunctuation: { record in
                    punctuation.value.asked += 1
                    if record.outcome == .exact { punctuation.value.exact += 1 }
                    if record.outcome == .rescued { punctuation.value.rescued += 1 }
                    // 每段一行：結果（採用／救回／丟掉）、原文、模型輸出、實際採用的文字。
                    let label = ["exact": "採用", "rescued": "救回", "rejected": "丟掉"][record.outcome.rawValue] ?? ""
                    print(["標點", label, record.input, (record.output ?? "無").replacingOccurrences(of: "\n", with: " "),
                           record.result ?? ""].joined(separator: "\t"))
                },
                onFiller: { edit in print("口頭禪\t\(edit.context)") }
            ) { _ in }
            print("模型呼叫 \(chooser.calls.value) 次")
            let marks = { (text: String) in text.filter { "，。？！、：；…".contains($0) }.count }
            let letters = { (text: String) in text.filter { $0.isLetter || $0.isNumber }.count }
            let before = paragraphs.reduce(0) { $0 + marks($1.original) }, after = paragraphs.reduce(0) { $0 + marks($1.polished) }
            let size = max(1, paragraphs.reduce(0) { $0 + letters($1.original) })
            let counts = punctuation.value
            print(String(format: "補標點：送模型 %d 段，採用 %d、救回 %d、丟掉 %d；標點每千字 %.0f → %.0f",
                         counts.asked, counts.exact, counts.rescued, counts.asked - counts.exact - counts.rescued,
                         Double(before) * 1000 / Double(size), Double(after) * 1000 / Double(size)))
        } else {
            paragraphs = try await Polisher.polishFreeform(transcript) { _ in }
        }
        var changed = 0
        for paragraph in paragraphs where paragraph.polished != paragraph.original {
            changed += 1
            print("原文\t\(paragraph.original)")
            print("潤飾\t\(paragraph.polished)")
        }
        print(String(format: "%@：%d 段，改了 %d 段，花 %.1f 秒", mode, paragraphs.count, changed, Date().timeIntervalSince(started)))
    default:
        throw RecheckError.unknownMode
    }
}

enum RecheckError: LocalizedError {
    case noLexicon, unknownMode
    var errorDescription: String? {
        switch self {
        case .noLexicon: "找不到字庫"
        case .unknownMode: "--recheck 只接受 forms、polish、freeform"
        }
    }
}

/// 記錄模型被問了幾次；RECHECK_VERBOSE 有設時印出每次的選項與選擇。
struct CountingChooser: SentenceChooser {
    let base: any SentenceChooser
    let verbose: Bool
    let calls = Atomic(0)

    func chooseSentence(from sentences: [String]) async throws -> Int? {
        calls.value += 1
        let choice = try await base.chooseSentence(from: sentences)
        if verbose {
            print("挑選\t" + sentences.enumerated().map { "\($0.offset + 1).\($0.element)" }.joined(separator: " | ") + "\t→ \(choice.map { String($0 + 1) } ?? "無")")
        }
        return choice
    }
}
