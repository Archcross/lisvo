import Foundation

public struct JobSettings: Sendable {
    public var engine: EngineKind
    public var language: TranscriptionLanguage
    public var speakerDetection: Bool
    /// nil 代表自動判斷人數。
    public var speakerCount: Int?
    public var separateOverlap: Bool
    /// Include experimental repetitions and cross-boundary replies.
    public var recoverReplies: Bool
    /// 使用者自填的人名、部門與術語。只有繁中精確模式使用。
    public var vocabulary: Vocabulary
    public var polish: Bool
    public var outputDirectory: URL

    public init(engine: EngineKind, language: TranscriptionLanguage, speakerDetection: Bool, speakerCount: Int?, polish: Bool, outputDirectory: URL, separateOverlap: Bool = false, recoverReplies: Bool = false, vocabulary: Vocabulary = Vocabulary()) {
        self.vocabulary = vocabulary
        self.engine = engine
        self.language = language
        self.speakerDetection = speakerDetection
        self.separateOverlap = separateOverlap
        self.recoverReplies = recoverReplies
        self.speakerCount = speakerCount
        self.polish = polish
        self.outputDirectory = outputDirectory
    }
}

/// 轉錄和分講者同時進行，各自回報進度。畫面要分開顯示，才不會互相覆蓋。
public enum PipelineTrack: Sendable {
    /// 讀取音檔、轉錄、潤飾、匯出。
    case transcription
    /// 分辨講者。
    case speakers
}

public enum PipelineEvent: Sendable {
    /// 目前在做什麼。
    case stage(PipelineTrack, String)
    case progress(PipelineTrack, Double)
    case liveSegments([TranscriptSegment])
    /// 原稿（已對好講者、還沒潤飾）已經存檔。
    case originalSaved(Transcript)
    /// 最終結果（已對好講者、已潤飾）。
    case transcriptReady(Transcript)
    /// 某一步失敗但不影響整體，例如 AI 潤飾無法使用。
    case notice(String)
}

public struct PipelineResult: Sendable {
    public let outputFolder: URL
    private var savedFiles: [Exporter.SavedFile]
    public var files: [URL] { savedFiles.map(\.url) }
    public private(set) var transcript: Transcript
    public var baseName: String { outputFolder.lastPathComponent }

    init(saving transcript: Transcript, to folder: URL) throws {
        outputFolder = folder
        self.transcript = transcript
        savedFiles = try Exporter.save(transcript, baseName: folder.lastPathComponent, to: folder)
    }

    /// 寫入成功才切換畫面使用的逐字稿。中途失敗時保留各檔已寫入的版本，供下次儲存比對。
    public mutating func renameSpeakers(_ names: [String: String]) throws -> [String] {
        let renamed = transcript.renamingSpeakers(names)
        let skipped = try Exporter.update(renamed, baseName: baseName, files: &savedFiles)
        if skipped.count < savedFiles.count { transcript = renamed }
        return skipped
    }

    /// 修改一句並更新已匯出的檔案。存檔規則和講者改名相同：使用者自己改過或移走的檔案不動。
    public mutating func correctSegment(_ id: UUID, to text: String) throws -> [String] {
        guard let corrected = transcript.correctingSegment(id, to: text) else { throw CocoaError(.fileWriteUnknown) }
        let skipped = try Exporter.update(corrected, baseName: baseName, files: &savedFiles)
        if skipped.count < savedFiles.count { transcript = corrected }
        return skipped
    }

    /// 講者名稱 → 聲紋。只在記憶體裡，不寫進輸出檔。
    public var voiceprints: [String: Voiceprint] = [:]
}

/// 一次轉錄的完整流程：讀音檔 → 轉錄（與分講者同時進行）→ 對講者 → 存原稿 → 潤飾與命名 → 匯出。
public enum TranscriptionPipeline {
    public static func run(
        input: URL,
        settings: JobSettings,
        onEvent: @escaping @Sendable (PipelineEvent) -> Void
    ) async throws -> PipelineResult {
        guard settings.engine != .accurate else { throw CocoaError(.featureUnsupported) }
        let started = Date()

        // 長錄音可能跑很久，期間不讓 Mac 進入睡眠。
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "轉錄音檔"
        )
        defer { ProcessInfo.processInfo.endActivity(activity) }

        let workDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Transcriber-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workDirectory) }

        onEvent(.stage(.transcription, "讀取音檔"))
        let audio = try await AudioNormalizer.normalize(input, into: workDirectory)

        // 分講者和轉錄互不依賴，同時開始。
        let speakerCount = settings.speakerCount
        let diarization: Task<Diarization, Error>? = settings.speakerDetection
            ? Task {
                try await Diarizer.shared.diarize(audio: audio.url, speakerCount: speakerCount) { event in
                    switch event {
                    case .status(let text): onEvent(.stage(.speakers, text))
                    case .progress(let value): onEvent(.progress(.speakers, value))
                    case .segments: break
                    }
                }
            }
            : nil

        if settings.language == .zhTW {
            // 字形修正與 AI 潤飾要用字庫，辨識期間先在背景載入。
            Task.detached(priority: .utility) { _ = ChineseLexicon.shared }
        }

        do {
            let engine: any SpeechEngine = switch settings.engine {
            case .fast: AppleSpeechEngine()
            case .standard, .precise:
                PrecisionEngine(compare: settings.engine == .precise, notice: { onEvent(.notice($0)) },
                                vocabulary: settings.vocabulary)
            case .accurate: throw CocoaError(.featureUnsupported)
            }
            let result = try await engine.transcribe(
                audio: audio.url,
                duration: audio.duration,
                language: settings.language
            ) { event in
                switch event {
                case .status(let text): onEvent(.stage(.transcription, text))
                case .progress(let value): onEvent(.progress(.transcription, value))
                case .segments(let segments):
                    // 即時顯示也套用中文排版。
                    let tidied = segments.map { segment in
                        var copy = segment
                        copy.text = TextCleanup.tidy(segment.text, chinese: settings.language.wantsTraditionalChinese)
                        return TextCleanup.correctingForms(copy, language: settings.language)
                    }
                    onEvent(.liveSegments(tidied))
                }
            }

            var segments = result.segments
            var speakers: Diarization?
            if let diarization {
                onEvent(.stage(.transcription, "等待分辨講者完成"))
                speakers = try await awaitDiarization(diarization, onEvent: onEvent)
                if let speakers { segments = SpeakerAssigner.assign(turns: speakers.turns, to: segments) }
            }
            let chinese = TextCleanup.isChinese(language: settings.language, detectedLanguage: result.detectedLanguage)
            segments = segments.compactMap { segment in
                var copy = segment
                copy.text = TextCleanup.tidy(segment.text, chinese: chinese)
                // 字形修正不需要 Apple Intelligence，有沒有開 AI 潤飾都做。
                copy = TextCleanup.correctingForms(copy, language: settings.language)
                return copy.text.isEmpty ? nil : copy
            }

            if settings.engine == .precise, settings.language == .zhTW || settings.recoverReplies,
               let turns = speakers?.turns, Set(turns.map(\.speaker)).count >= 2 {
                let gaps = ReplyRecovery.plan(segments, boundaries: result.reviewBoundaries, focused: !settings.recoverReplies)
                do {
                    let replies = try await ReplyWorker.recognize(gaps, audio: audio.url) {
                        onEvent(.stage(.transcription, $0))
                    }
                    let count = ReplyRecovery.merge(replies, gaps: gaps, into: &segments)
                    onEvent(.stage(.transcription, "短回應檢查完成，補回 \(count) 處"))
                } catch {
                    try Task.checkCancellation()
                    onEvent(.notice("短回應重聽失敗，已保留原辨識結果。"))
                }
            }
            try Task.checkCancellation()
            // Compare separated voices with the transcript *after* gap recovery,
            // so a quiet reply cannot be inserted a second time.
            if settings.separateOverlap, settings.engine == .precise, speakers != nil, let model = OverlapWorker.model {
                do {
                    let windows = try await OverlapWorker.recognize(audio: audio.url, model: model) {
                        onEvent(.stage(.transcription, $0))
                    }
                    try Task.checkCancellation()
                    let endings = OverlapRecovery.merge(windows, into: &segments)
                    let count = endings + InterjectionRecovery.merge(windows, into: &segments)
                    onEvent(.stage(.transcription, "重疊語音檢查完成，補回 \(count) 處"))
                } catch {
                    try Task.checkCancellation()
                    onEvent(.notice("重疊語音分離失敗，已保留原辨識結果。"))
                }
            }
            try Task.checkCancellation()
            if settings.engine == .precise, settings.language == .zhTW,
               case .available = Polisher.availability(for: settings.language, detectedLanguage: result.detectedLanguage) {
                do {
                    let review = try await SemanticReview.run(segments, using: AppleSemanticJudge()) {
                        onEvent(.stage(.transcription, $0))
                    }
                    try Task.checkCancellation()
                    segments = review.segments
                    onEvent(.stage(.transcription, "同音詞校對完成，核對 \(review.checked) 處，修正 \(review.changes.count) 處"))
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    onEvent(.notice("Apple Intelligence 同音詞校對中斷，已保留校對前的逐字稿。"))
                }
            }
            try Task.checkCancellation()
            if settings.engine == .precise, settings.language == .zhTW {
                TaiwanTranscriptSpelling.apply(to: &segments)
                do {
                    let punctuated = try await PrecisionPunctuation.run(segments) {
                        onEvent(.stage(.transcription, $0))
                    }
                    try Task.checkCancellation()
                    segments = punctuated.segments
                    onEvent(.stage(.transcription, "標點與斷句完成，補入 \(punctuated.inserted) 處、斷句升級 \(punctuated.upgraded) 處"))
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    onEvent(.notice("標點模型不可用，已保留原標點。\(error.localizedDescription)"))
                }
            }
            let transcript = Transcript(
                sourceFileName: input.lastPathComponent,
                engine: settings.engine,
                language: settings.language,
                detectedLanguage: result.detectedLanguage,
                audioDuration: audio.duration,
                processingSeconds: 0,
                speakerDetection: speakers != nil,
                segments: segments
            )
            // 轉完、還沒存原稿前按了停止，照舊不存檔。
            try Task.checkCancellation()
            var saved = try await saveThenRefine(
                transcript,
                originalName: input.deletingPathExtension().lastPathComponent,
                outputDirectory: settings.outputDirectory,
                started: started,
                polish: settings.polish ? { try await polish($0, onEvent: onEvent) } : nil,
                name: { await Titler.outputName(for: $0, fallback: $1) },
                onEvent: onEvent
            )
            saved.voiceprints = speakers?.voiceprints() ?? [:]
            return saved
        } catch {
            diarization?.cancel()
            throw error
        }
    }

    /// 先用原錄音檔名把原稿存好，再潤飾、用內容命名，最後換成正式的資料夾。
    /// 潤飾可能要好幾分鐘；期間按停止、出錯或 App 被關掉，轉好的原稿都還在。
    static func saveThenRefine(
        _ original: Transcript,
        originalName: String,
        outputDirectory: URL,
        started: Date,
        polish: ((Transcript) async throws -> [PolishedParagraph]?)?,
        name: (Transcript, String) async -> (name: String, notice: String?),
        onEvent: @Sendable (PipelineEvent) -> Void
    ) async throws -> PipelineResult {
        var transcript = original
        if original.engine == .precise { transcript.polished = nil }
        transcript.processingSeconds = Date().timeIntervalSince(started)
        let originalFolder = uniqueFolder(in: outputDirectory, title: originalName, date: started)
        let savedOriginal = try PipelineResult(saving: transcript, to: originalFolder)
        onEvent(.originalSaved(transcript))

        // 精確模式只輸出原稿，沿用原檔名。即使讀到舊的潤飾偏好也不送交生成模型。
        if original.engine == .precise {
            onEvent(.transcriptReady(savedOriginal.transcript))
            return savedOriginal
        }

        if let polish {
            do {
                transcript.polished = try await polish(transcript)
            } catch {
                onEvent(.notice(Task.isCancelled || error is CancellationError
                    ? "已停止 AI 潤飾，原稿已存檔"
                    : "AI 潤飾失敗，原稿已存檔：\(error.localizedDescription)"))
            }
        }

        // 用內容摘要當資料夾與檔名，錄音檔名常常看不出是哪一場；原檔名仍記在 JSON 的 sourceFileName。
        var finalName = originalName
        if !Task.isCancelled {
            onEvent(.stage(.transcription, "用內容命名"))
            let naming = await name(transcript, originalName)
            // 命名途中按停止時沿用原檔名，不必再提示原因。
            if !Task.isCancelled {
                finalName = naming.name
                if let notice = naming.notice { onEvent(.notice(notice)) }
            }
        }

        transcript.processingSeconds = Date().timeIntervalSince(started)
        let folder = finalName == originalName
            ? originalFolder
            : uniqueFolder(in: outputDirectory, title: finalName, date: started)
        let result: PipelineResult
        do {
            result = try PipelineResult(saving: transcript, to: folder)
            if folder != originalFolder { removeOriginal(savedOriginal.files, in: originalFolder) }
        } catch {
            result = savedOriginal
            onEvent(.notice("完整版存檔失敗，已保留原稿：\(error.localizedDescription)"))
        }
        onEvent(.transcriptReady(result.transcript))
        return result
    }

    /// 只刪自己寫的檔案；使用者在這段期間放了別的東西進去，資料夾就留著。
    private static func removeOriginal(_ files: [URL], in folder: URL) {
        files.forEach { try? FileManager.default.removeItem(at: $0) }
        let rest = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? ["?"]
        if rest.allSatisfy({ $0 == ".DS_Store" }) { try? FileManager.default.removeItem(at: folder) }
    }

    /// 潤飾不能用時提示原因並回傳 nil。
    private static func polish(
        _ transcript: Transcript,
        onEvent: @escaping @Sendable (PipelineEvent) -> Void
    ) async throws -> [PolishedParagraph]? {
        switch Polisher.availability(for: transcript.language, detectedLanguage: transcript.detectedLanguage) {
        case .available:
            return try await Polisher.polish(transcript) { event in
                switch event {
                case .status(let text): onEvent(.stage(.transcription, text))
                case .progress(let value): onEvent(.progress(.transcription, value))
                case .segments: break
                }
            }
        case .unavailable(let reason):
            onEvent(.notice("略過 AI 潤飾：\(reason)"))
            return nil
        }
    }

    /// 等分講者完成。等待中按下停止時，連分講者一起取消。
    /// 分講者本身失敗（例如模型下載不了）時不讓整個工作失敗：回傳 nil，改成不分講者繼續，並提示使用者。
    private static func awaitDiarization(
        _ diarization: Task<Diarization, Error>,
        onEvent: @Sendable (PipelineEvent) -> Void
    ) async throws -> Diarization? {
        do {
            return try await withTaskCancellationHandler {
                try await diarization.value
            } onCancel: {
                diarization.cancel()
            }
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            onEvent(.notice("分辨講者失敗，改為不分講者：\(error.localizedDescription)"))
            return nil
        }
    }

    /// 每次轉錄放進自己的資料夾：「2026-10-28 2130-主旨」，時間是開始轉錄（或開始即時字幕）的時間，同名時加序號。
    /// 日期在前，Finder 依名稱排序就是依時間排序。裡面的檔案用同一個名稱開頭，單獨搬走也看得出是哪一場。
    public static func uniqueFolder(in directory: URL, title: String, date: Date) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        // 檔名上限 255 位元組：主旨太長就截短，留空間給日期、序號與「_時間軸.txt」這類結尾。
        var title = title
        while title.utf8.count > 200 { title.removeLast() }
        let stem = "\(formatter.string(from: date))-\(title)"
        var candidate = directory.appendingPathComponent(stem, isDirectory: true)
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(stem) (\(index))", isDirectory: true)
            index += 1
        }
        return candidate
    }
}
