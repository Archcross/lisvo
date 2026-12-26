import Foundation

/// 台灣華語以 Qwen 為主。精確模式才啟用 Apple 語音及本機語言模型。
struct PrecisionEngine: SpeechEngine {
    let compare: Bool
    let notice: @Sendable (String) -> Void
    var vocabulary = Vocabulary()

    func transcribe(audio: URL, duration: Double, language: TranscriptionLanguage,
                    onEvent: @escaping @Sendable (EngineEvent) -> Void) async throws -> EngineResult {
        guard language == .zhTW else { throw QwenError.language }
        let worker = try await QwenWorker(onEvent: onEvent)
        let chunks = try await worker.recognize(audio: audio, duration: duration, onEvent: onEvent)
        var apple: [TranscriptSegment] = []
        var chooser: (any SentenceChooser)?
        if compare {
            try Task.checkCancellation()
            do {
                apple = try await AppleSpeechEngine().transcribe(
                    audio: audio, duration: duration, language: language
                ) { event in
                    switch event {
                    case .status(let status): onEvent(.status("Apple 語音比對・" + status))
                    case .progress: onEvent(event)
                    case .segments: break // 不把第二份稿重複加到畫面
                    }
                }.segments
                if apple.isEmpty { notice("Apple 語音沒有回傳文字，已保留 Qwen 逐字稿。") }
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                notice("Apple 語音比對失敗，已保留 Qwen 逐字稿。\(error.localizedDescription)")
            }
            if !apple.isEmpty {
                switch Polisher.availability(for: .zhTW, detectedLanguage: nil) {
                case .available: chooser = VerbatimChooser(judge: AppleSemanticJudge())
                case .unavailable(let reason): notice(reason + "已比對兩份逐字稿，未進行 AI 選詞。")
                }
            }
        }
        return try await combine(chunks, apple: apple, chooser: chooser, recheck: { windows in
            try await worker.recognize(audio: audio, duration: duration, windows: windows, onEvent: onEvent)
        }, onEvent: onEvent)
    }

    func combine(_ chunks: [QwenWorker.Chunk], apple: [TranscriptSegment],
                 chooser: (any SentenceChooser)?,
                 recheck: (@Sendable ([QwenWorker.Window]) async throws -> [QwenWorker.Chunk])? = nil,
                 onEvent: @escaping @Sendable (EngineEvent) -> Void) async throws -> EngineResult {
        let partitions = PrecisionAlignment.partition(PrecisionAlignment.words(from: apple), by: chunks)
        var output: [TranscriptSegment] = []
        var recovered = 0, changed = 0, checked = 0
        var reviewer = chooser
        if compare { onEvent(.status("對齊時間並比對全文用詞")) }
        var alignments: [PrecisionAlignment] = []
        for (chunk, words) in zip(chunks, partitions) {
            try Task.checkCancellation()
            alignments.append(PrecisionAlignment(chunk: chunk, apple: words))
        }
        let review = PrecisionReview(alignments: alignments)
        var confirmations: [QwenWorker.Chunk] = []
        var spokenRequests: [Int: [(SpokenReview, Int)]] = [:]
        var recuts: [Int: [(MultiCutReview, [Int])]] = [:]
        var termRequests = [Int: [(RecordingTerm, Range<Int>)]]()
        var opening: OpeningReview?
        var termCount = 0
        var cutCount = 0, cutWindows = 0
        var contexts = [Int: ContextReview]()
        var contextRequests = [Int: [Int]]()
        var contextCount = 0, contextWindows = 0
        var spokenCount = 0, extraWindows = 0
        if compare, let recheck, let duration = chunks.last?.end, duration > 14 {
            var windows = review.requests.map { QwenWorker.Window(center: $0.candidate.center, duration: duration) }
            let originalCount = windows.count
            for (i, alignment) in alignments.enumerated() {
                for edit in alignment.spoken {
                    let window = edit.window(chunk: chunks[i], duration: duration)
                    let request = windows.firstIndex(of: window) ?? windows.count
                    if request == windows.count { windows.append(window) }
                    spokenRequests[i, default: []].append((edit, request))
                }
            }
            extraWindows = windows.count - originalCount
            let previousCount = windows.count
            let evidence = ContextReview.Evidence(drafts: chunks.map(\.text))
            for (i, alignment) in alignments.enumerated() where !alignment.contextGaps.isEmpty {
                let context = ContextReview(alignment, before: i > 0 ? chunks[i-1].text : "",
                                            chunk: chunks[i], duration: duration, evidence: evidence)
                contexts[i] = context
                if let replay = context.replay {
                    for window in replay.windows {
                        let index = windows.firstIndex(of: window) ?? windows.count
                        if index == windows.count { windows.append(window) }
                        contextRequests[i, default: []].append(index)
                    }
                }
            }
            contextWindows = windows.count - previousCount
            let prior = windows.count
            let plan = MultiCutReview.plan(alignments, chunks: chunks)
            for i in plan.keys.sorted() {
                for check in plan[i] ?? [] {
                    let positions = check.windows.map { window -> Int in
                        if let existing = windows.firstIndex(of: window) { return existing }
                        windows.append(window)
                        return windows.count - 1
                    }
                    recuts[i, default: []].append((check, positions))
                }
            }
            cutWindows = windows.count - prior
            for term in RecordingTerm.plan(chunks, apple: partitions, alignments: alignments) {
                let start = windows.count
                windows += term.windows
                termRequests[term.chunk, default: []].append((term, start..<windows.count))
            }
            if let first = chunks.first, first.start == 0, let words = partitions.first,
               let request = OpeningReview(text: first.text, apple: words, duration: duration) {
                opening = request
                windows += request.windows
            }
            do {
                if !windows.isEmpty {
                    let result = try await recheck(windows)
                    if result.count == windows.count { confirmations = result }
                }
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                notice("局部重聽失敗，已保留其他辨識結果。")
            }
        }
        let corrections = review.corrections(replays: Array(confirmations.prefix(review.requests.count)))
        var vocabularyClips: [QwenWorker.Chunk] = []
        var vocabularyCount = 0
        if compare, !vocabulary.terms.isEmpty, let recheck {
            onEvent(.status("用常用詞重聽"))
            do {
                let windows = chunks.map { QwenWorker.Window(start: $0.start, end: $0.end, vocabulary: vocabulary.prompt) }
                let result = try await recheck(windows)
                if result.count == chunks.count { vocabularyClips = result }
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                notice("常用詞重聽失敗，已保留其他辨識結果。")
            }
        }
        if compare { onEvent(.status("核對用詞差異")) }
        for (i, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            let words = partitions[i]
            if chunk.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let first = words.first, let last = words.last {
                    output.append(TranscriptSegment(start: max(first.start, chunk.start),
                        end: min(last.end, chunk.end), text: words.map(\.text).joined(), words: words))
                    recovered += 1
                }
                continue
            }
            let alignment = alignments[i]
            var reviewed = chunk.text
            if let active = reviewer, !alignment.alternatives.isEmpty {
                do {
                    reviewed = try await alignment.reviewed(using: active,
                        before: i > 0 ? chunks[i-1].text : "",
                        after: i+1 < chunks.count ? chunks[i+1].text : "")
                    checked += alignment.alternatives.count
                    if reviewed != chunk.text { changed += 1 }
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    reviewer = nil
                    notice("Apple Intelligence 校對中斷，未確認的詞保留 Qwen 原文。")
                }
            }
            if let replacements = corrections[i] {
                var chosen = Array(reviewed)
                for candidate in replacements {
                    chosen.replaceSubrange(candidate.span, with: candidate.other)
                }
                reviewed = String(chosen)
            }
            var edits: [Int: SpokenReview] = [:]
            if let requests = spokenRequests[i] {
                let current = Array(reviewed)
                for (edit, request) in requests where request < confirmations.count {
                    if edit.supported(by: confirmations[request].text, in: current) {
                        edits[edit.position] = edit
                    }
                }
            }
            spokenCount += edits.count
            if let context = contexts[i] {
                var options = context.edits
                if let request = contextRequests[i], let replay = context.replay,
                   request.allSatisfy({ $0 < confirmations.count }),
                   let option = replay.confirmed(request.map { confirmations[$0] }, original: alignment.text) {
                    options.append(option)
                }
                var result = Array(reviewed)
                for option in options {
                    let range = option.range
                    guard result[range].elementsEqual(alignment.text[range]),
                          !range.contains(where: { edits[$0] != nil }) else { continue }
                    result.replaceSubrange(range, with: option.replacement)
                    contextCount += 1
                }
                reviewed = String(result)
            }
            if let checks = recuts[i] {
                var result = Array(reviewed)
                for (check, positions) in checks {
                    guard positions.allSatisfy({ $0 < confirmations.count }),
                          !check.span.contains(where: { edits[$0] != nil }) else { continue }
                    let clips = positions.map { confirmations[$0] }
                    guard let edit = check.accepted(clips, in: result) else { continue }
                    result.replaceSubrange(edit.range, with: edit.replacement)
                    cutCount += 1
                }
                reviewed = String(result)
            }
            var lines = alignment.segments(reviewed, edits: edits)
            for (term, range) in termRequests[i] ?? [] where range.upperBound <= confirmations.count {
                if term.apply(Array(confirmations[range]), to: &lines) { termCount += 1 }
            }
            if i < vocabularyClips.count {
                vocabularyCount += VocabularyReview.apply(vocabularyClips[i].text, vocabulary: vocabulary, to: &lines)
            }
            if i == 0, let opening, opening.apply(Array(confirmations.suffix(2)), to: &lines) {
                notice("開頭兩次重聽與 Apple 語音一致，已補回起始詞。")
            }
            output += lines
            if compare { onEvent(.progress(Double(i+1) / Double(chunks.count))) }
        }
        try Task.checkCancellation()
        guard !output.isEmpty else { throw QwenError.empty }
        if recovered > 0 { notice("Qwen 有 \(recovered) 段空白，已用 Apple 語音補回。") }
        if compare && (!corrections.isEmpty || !confirmations.isEmpty || checked > 0) {
            let confirmed = corrections.values.reduce(0) { $0 + $1.count } - review.repeated.count
            notice("全文比對採用 \(review.repeated.count) 處，重聽 \(min(review.requests.count, confirmations.count)) 段採用 \(confirmed) 處，AI 核對 \(checked) 處、修正 \(changed) 段。")
        }
        if extraWindows > 0 && !confirmations.isEmpty {
            notice("另外重聽 \(extraWindows) 段，補字或修正短詞 \(spokenCount) 處。")
        }
        if contextCount > 0 || (contextWindows > 0 && !confirmations.isEmpty) {
            notice("上下文核對另外重聽 \(confirmations.isEmpty ? 0 : contextWindows) 段，修正 \(contextCount) 處。")
        }
        if cutWindows > 0 && !confirmations.isEmpty {
            notice("多切點重聽新增 \(cutWindows) 段，修正 \(cutCount) 處。")
        }
        if vocabularyCount > 0 { notice("依常用詞重聽並修正 \(vocabularyCount) 處。") }
        if termCount > 0 { notice("已依本次錄音的英文拼法複核並修正 \(termCount) 處。") }
        var result = EngineResult(segments: output, detectedLanguage: "zh")
        if compare { result.reviewBoundaries = chunks.dropFirst().map(\.start) }
        return result
    }
}
