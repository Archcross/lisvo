import Foundation
import TranscriberCore

/// 即時字幕：擷取聲音、辨識、草稿、存檔。翻譯在 LiveTranslationModel。
extension AppModel {
    // MARK: - 即時字幕

    /// 字幕視窗保留最近幾句定案。視窗只顯示最後幾行，更早的早就捲出去了；只留幾句，每次更新重新排版的文字才不會越來越長。
    static let subtitleHistory = 3

    /// 字幕視窗的原文：最近幾句定案，接上正在說的。字幕視窗從底部往上滾，舊的從上緣捲出去。
    var subtitleSourceText: String {
        var parts = segments.suffix(Self.subtitleHistory).map(\.text)
        if !liveVolatile.isEmpty { parts.append(liveVolatile) }
        return parts.joined(separator: liveLanguage.separatesWordsWithSpaces ? " " : "")
    }

    func toggleLive() {
        Task {
            if isLive { await stopLive() } else { await startLive() }
        }
    }

    /// 擷取電腦聲音或麥克風、即時辨識，字幕顯示在浮動視窗，定案的句子同時列在主視窗。
    /// 只用 Mac 內建辨識，不分講者、不潤飾；語言用「聽」選的那一種。
    private func startLive() async {
        guard !isLive, !isStartingLive, !isRunning, canSave(to: outputDirectory) else { return }
        chosenTask = .live
        isStartingLive = true
        isLive = true
        defer { isStartingLive = false }

        playback.unload()
        clearSpeakers()
        inputURL = nil
        inputFromInbox = false
        playingSegmentID = nil
        phase = .idle
        segments = []
        isFinalized = false
        notices = []
        liveVolatile = ""
        sideStageText = ""
        progress = nil
        stageText = "準備即時字幕"
        liveLanguage = liveSource
        liveAudioInUse = liveAudio

        // 辨識結果依序排進串流，由主執行緒照順序更新畫面，避免先後顛倒。
        let (events, continuation) = AsyncStream.makeStream(of: LiveEvent.self, bufferingPolicy: .unbounded)
        liveEvents = continuation
        liveConsumer = Task { @MainActor [weak self] in
            for await event in events { self?.handleLive(event) }
        }

        do {
            let transcriber = try await LiveTranscriber.start(
                language: liveLanguage,
                withEnglish: liveTranslation.needsEnglishRecognition && liveTranslation.isAvailable(listening: liveLanguage),
                onStatus: { [weak self] text in Task { @MainActor in self?.stageText = text } },
                onEvent: { continuation.yield($0) }
            )
            let capture = liveAudioInUse.makeCapture(
                onBuffer: { transcriber.append($0) },
                onStop: { [weak self] error in Task { @MainActor in self?.liveStoppedBySystem(error) } }
            )
            do {
                try await capture.start()
            } catch {
                _ = await transcriber.finish()
                throw error
            }
            liveTranscriber = transcriber
            liveCapture = capture
            liveStartedAt = Date()
            stageText = "即時字幕中"
            startDraft()
            await translation.prepare(target: liveTranslation, listening: liveLanguage)
            subtitleWindow.show(model: self, translating: translation.isActive)
        } catch {
            continuation.finish()
            await liveConsumer?.value
            liveEvents = nil
            liveConsumer = nil
            translation.reset()
            isLive = false
            stageText = ""
            phase = .failed(error.localizedDescription)
        }
    }

    /// 停止擷取，等最後一句定案，存成和檔案轉錄相同格式的逐字稿（存到本機的輸出資料夾）。
    private func stopLive() async {
        guard isLive, !isStartingLive, let transcriber = liveTranscriber else { return }
        stageText = "結束即時字幕"
        let capture = liveCapture
        liveCapture = nil
        liveTranscriber = nil
        await capture?.stop()
        let finalSegments = await transcriber.finish()
        liveEvents?.finish()
        await liveConsumer?.value
        liveEvents = nil
        liveConsumer = nil
        // 最後幾句還在排隊翻譯，等它們翻完再存檔。
        let translated = await translation.finish()
        let translationTarget = translation.target
        // 先接手草稿：命名期間可能又開始下一場字幕。
        let draft = liveDraft
        liveDraft = nil
        isSavingLive = true
        defer { isSavingLive = false }
        translation.reset()
        subtitleWindow.hide()
        liveVolatile = ""
        segments = finalSegments
        isFinalized = true
        isLive = false

        guard !finalSegments.isEmpty else {
            draft?.discard()
            stageText = "已停止（沒有辨識到文字）"
            return
        }
        let duration = Date().timeIntervalSince(liveStartedAt ?? Date())
        stageText = "用內容命名"
        do {
            let folder = try await saveLive(
                segments: finalSegments,
                source: liveAudioInUse.label,
                language: liveLanguage,
                duration: duration,
                startedAt: liveStartedAt ?? Date(),
                translations: translated,
                target: translationTarget
            )
            draft?.discard()
            phase = .finished(folder)
            stageText = "已存檔"
        } catch {
            phase = .failed("即時字幕存檔失敗，下次打開 Lisvo 會再存一次：\(error.localizedDescription)")
        }
    }

    /// 用內容命名，存成和檔案轉錄相同格式的逐字稿。停止字幕與救回草稿共用。
    private func saveLive(
        segments: [TranscriptSegment],
        source: String,
        language: TranscriptionLanguage,
        duration: Double,
        startedAt: Date,
        translations: [String: String]?,
        target: TranslationTarget
    ) async throws -> URL {
        let transcript = Transcript(
            sourceFileName: source,
            engine: .fast,
            language: language,
            detectedLanguage: nil,
            audioDuration: duration,
            processingSeconds: duration,
            speakerDetection: false,
            segments: segments
        )
        let naming = await Titler.outputName(for: transcript, fallback: "即時字幕")
        let folder = TranscriptionPipeline.uniqueFolder(
            in: outputDirectory,
            title: naming.name,
            date: startedAt
        )
        _ = try Exporter.write(transcript, baseName: folder.lastPathComponent, to: folder)
        if let translations {
            let text = LiveTranslationExport.text(segments: segments, cache: translations, target: target)
            try Exporter.withNotice(text).write(to: folder.appendingPathComponent("\(folder.lastPathComponent)_翻譯.txt"), atomically: true, encoding: .utf8)
        }
        return folder
    }

    // MARK: - 字幕草稿

    private func startDraft() {
        do {
            liveDraft = try LiveDraft(
                startedAt: liveStartedAt ?? Date(),
                language: liveLanguage,
                source: liveAudioInUse.label,
                translation: liveTranslation == .off ? nil : liveTranslation
            )
        } catch {
            draftFailed(error)
        }
    }

    /// 草稿寫不進去時字幕照常進行，只提示一次。
    func writeDraft(_ write: (LiveDraft) throws -> Void) {
        guard let liveDraft else { return }
        do {
            try write(liveDraft)
        } catch {
            // 已寫進去的部分留著，仍然可以救回。
            draftFailed(error)
        }
    }

    private func draftFailed(_ error: Error) {
        let text = "字幕草稿無法寫入，請記得按「停止字幕」存檔：\(error.localizedDescription)"
        if !notices.contains(text) { notices.append(text) }
    }

    /// 上次字幕沒有正常結束（當機、強制結束）時，把草稿存成逐字稿。
    func recoverDrafts() async {
        for draft in LiveDraft.recoverable() {
            do {
                let folder = try await saveLive(
                    segments: draft.segments,
                    source: draft.source,
                    language: draft.language,
                    duration: draft.segments.last?.end ?? 0,
                    startedAt: draft.startedAt,
                    translations: draft.translation == nil ? nil : draft.translations,
                    target: draft.translation ?? .off
                )
                draft.discard()
                notices.append("上次的即時字幕沒有正常結束，已救回並存檔")
                // 使用者已經開始做別的事，就不換掉畫面。
                guard inputURL == nil, !isRunning, !isLive, !isSavingLive else { continue }
                segments = draft.segments
                isFinalized = true
                phase = .finished(folder)
                stageText = "已救回"
            } catch {
                notices.append("上次的即時字幕救回失敗，下次打開會再試：\(error.localizedDescription)")
            }
        }
    }

    /// 停止字幕並等到存檔完成。
    func finishLiveBeforeQuit() async {
        // 剛按開始、還在準備時，等它準備好才能停。
        while isStartingLive { try? await Task.sleep(for: .milliseconds(100)) }
        await stopLive()
        // 使用者先按過停止、正在收尾時，上面會直接返回，在這裡等它存完。
        while isLive || isSavingLive { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private func handleLive(_ event: LiveEvent) {
        guard isLive else { return }
        switch event {
        case .volatile(let text):
            liveVolatile = text
            writeDraft { try $0.updateVolatile(text) }
            translation.volatileChanged(to: text)
        case .finalized(let segment):
            translation.willFinalize(segment)
            segments.append(segment)
            writeDraft { try $0.append(segment) }
            translation.didFinalize(segment)
        }
    }

    /// 中途停止擷取（例如從選單列的錄製圖示關掉、換了麥克風後接不回去）：照常結束並存檔。
    private func liveStoppedBySystem(_ error: Error) {
        guard isLive, liveCapture != nil else { return }
        notices.append("聲音擷取中斷：\(error.localizedDescription)")
        Task { await stopLive() }
    }
}
