import Foundation
import Testing
@testable import TranscriberCore

@Suite struct SpeakerAssignerTests {
    let turns = [
        SpeakerTurn(speaker: "講者 1", start: 0, end: 5),
        SpeakerTurn(speaker: "講者 2", start: 5.2, end: 10),
    ]

    @Test func assignsSpeakerWithLargestOverlap() {
        let segment = TranscriptSegment(start: 3, end: 9, text: "沒有字詞時間")
        let result = SpeakerAssigner.assign(turns: turns, to: [segment])
        #expect(result.count == 1)
        #expect(result[0].speaker == "講者 2")
    }

    @Test func splitsSentenceWhenSpeakerChangesMidway() {
        let words = [
            TimedWord(text: "我先", start: 3.0, end: 3.6),
            TimedWord(text: "說完。", start: 3.6, end: 4.8),
            TimedWord(text: "好的", start: 5.3, end: 5.9),
            TimedWord(text: "我接著講。", start: 5.9, end: 7.0),
        ]
        let segment = TranscriptSegment(start: 3, end: 7, text: "我先說完。好的我接著講。", words: words)
        let result = SpeakerAssigner.assign(turns: turns, to: [segment])
        #expect(result.map(\.speaker) == ["講者 1", "講者 2"])
        #expect(result.map(\.text) == ["我先說完。", "好的我接著講。"])
        #expect(result[1].start == 5.3)
    }

    @Test func mergesTooShortRunsIntoNeighbour() {
        // 中間 0.3 秒被判成講者 2，是邊界誤差，應併回講者 1。
        let shortTurns = [
            SpeakerTurn(speaker: "講者 1", start: 0, end: 2),
            SpeakerTurn(speaker: "講者 2", start: 2, end: 2.3),
            SpeakerTurn(speaker: "講者 1", start: 2.3, end: 5),
        ]
        let words = [
            TimedWord(text: "今天", start: 0.5, end: 1.5),
            TimedWord(text: "的", start: 2.0, end: 2.3),
            TimedWord(text: "會議", start: 2.4, end: 3.5),
        ]
        let segment = TranscriptSegment(start: 0.5, end: 3.5, text: "今天的會議", words: words)
        let result = SpeakerAssigner.assign(turns: shortTurns, to: [segment])
        #expect(result.count == 1)
        #expect(result[0].speaker == "講者 1")
        #expect(result[0].text == "今天的會議")
    }

    @Test func fallsBackToNearestSpeakerWithinTolerance() {
        let segment = TranscriptSegment(start: 10.5, end: 11, text: "尾巴")
        #expect(SpeakerAssigner.assign(turns: turns, to: [segment])[0].speaker == "講者 2")

        let farAway = TranscriptSegment(start: 30, end: 31, text: "很遠")
        #expect(SpeakerAssigner.assign(turns: turns, to: [farAway])[0].speaker == nil)
    }

    @Test func leavesSegmentsUntouchedWithoutTurns() {
        let segment = TranscriptSegment(start: 0, end: 1, text: "一句")
        #expect(SpeakerAssigner.assign(turns: [], to: [segment]) == [segment])
    }
}

@Suite struct ExporterTests {
    func transcript(speakers: Bool) -> Transcript {
        Transcript(
            sourceFileName: "會議.m4a",
            engine: .fast,
            language: .zhTW,
            detectedLanguage: "zh-TW",
            audioDuration: 10,
            processingSeconds: 1,
            speakerDetection: speakers,
            segments: [
                TranscriptSegment(start: 0, end: 1.5, text: "大家好。", speaker: "講者 1"),
                TranscriptSegment(start: 1.5, end: 3.25, text: "開始吧。", speaker: "講者 1"),
                TranscriptSegment(start: 3725.5, end: 3727.004, text: "好的。", speaker: "講者 2"),
            ]
        )
    }

    @Test func formatsClock() {
        #expect(Exporter.clock(0) == "00:00:00")
        #expect(Exporter.clock(3725.5) == "01:02:05")
        #expect(Exporter.clock(3727.004, millisecondSeparator: ",") == "01:02:07,004")
        #expect(Exporter.clock(59.9996, millisecondSeparator: ".") == "00:01:00.000")
        #expect(Exporter.clock(-3) == "00:00:00")
        #expect(Exporter.clock(.nan) == "00:00:00")
    }

    @Test func plainTextGroupsBySpeakerWithoutSpacesForChinese() {
        #expect(Exporter.plainText(transcript(speakers: true)) == "講者 1：大家好。開始吧。\n\n講者 2：好的。\n")
        #expect(Exporter.plainText(transcript(speakers: false)) == "大家好。開始吧。\n\n好的。\n")
    }

    @Test func srtHasSpeakerAndMilliseconds() {
        let srt = Exporter.srt(transcript(speakers: true))
        #expect(srt.hasPrefix("1\n00:00:00,000 --> 00:00:01,500\n講者 1：大家好。\n"))
        #expect(srt.contains("3\n01:02:05,500 --> 01:02:07,004\n講者 2：好的。\n"))
    }

    @Test func vttUsesVoiceTags() {
        let vtt = Exporter.vtt(transcript(speakers: true))
        #expect(vtt.hasPrefix("WEBVTT\n\nNOTE\n\(Exporter.notice)\n\n00:00:00.000 --> 00:00:01.500\n<v 講者 1>大家好。\n"))
    }

    @Test func maxqdaPutsSpeakerOnOwnLine() {
        let text = Exporter.maxqdaText(transcript(speakers: true))
        #expect(text == "講者 1\n[00:00:00] - 大家好。 [00:00:01] - 開始吧。 \n\n講者 2\n[01:02:05] - 好的。\n")
    }

    @Test func writesAllFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try Exporter.write(transcript(speakers: true), baseName: "會議", to: folder)
        #expect(Set(files.map(\.lastPathComponent)) == [
            "會議.txt", "會議_時間軸.txt", "會議_maxqda.txt",
            "會議.srt", "會議.vtt", "會議.json",
        ])
        let decoded = try JSONDecoder().decode(Transcript.self, from: Data(contentsOf: folder.appendingPathComponent("會議.json")))
        #expect(decoded.segments.count == 3)
    }

    @Test func everyFileCarriesTheNoticeExceptSRT() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var transcript = transcript(speakers: true)
        transcript.polished = [PolishedParagraph(start: 0, end: 2, speaker: "講者 1", original: "大家好。", polished: "大家好。", didPolish: true)]
        for url in try Exporter.write(transcript, baseName: "會議", to: folder) {
            let text = try String(contentsOf: url, encoding: .utf8)
            switch url.pathExtension {
            case "txt": #expect(text.hasPrefix(Exporter.notice + "\n\n"))
            case "vtt": #expect(text.contains("NOTE\n" + Exporter.notice + "\n\n"))
            case "json":
                let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
                #expect(object?["notice"] as? String == Exporter.notice)
            default: #expect(url.pathExtension == "srt" && !text.contains("語音轉出"))
            }
        }
        // 說明裡有空行或箭頭會弄壞 VTT 的註解。
        #expect(!Exporter.notice.contains("\n\n") && !Exporter.notice.contains("-->"))
    }
}

@Suite struct PolisherTests {
    @Test func chunksJoinSameSpeakerAndRespectLimit() {
        let long = String(repeating: "字", count: Polisher.maxCharactersPerChunk - 5)
        let segments = [
            TranscriptSegment(start: 0, end: 1, text: "第一句。", speaker: "講者 1"),
            TranscriptSegment(start: 1, end: 2, text: "第二句。", speaker: "講者 1"),
            TranscriptSegment(start: 2, end: 3, text: long, speaker: "講者 1"),
            TranscriptSegment(start: 3, end: 4, text: "換人。", speaker: "講者 2"),
        ]
        let chunks = Polisher.chunks(from: segments, separator: "")
        #expect(chunks.map(\.text) == ["第一句。第二句。", long, "換人。"])
        #expect(chunks[0].end == 2)
    }
}

@Suite struct TextCleanupTests {
    @Test func tidyRemovesSpacesAroundChinesePunctuationOnly() {
        #expect(TextCleanup.tidy(" 大家好 ，今天 開會 。 ", chinese: true) == "大家好，今天開會。")
        #expect(TextCleanup.tidy("還是 landing page 的問題 ？", chinese: true) == "還是 landing page 的問題？")
        #expect(TextCleanup.tidy("Hello world, again.", chinese: false) == "Hello world, again.")
    }

    @Test func convertsHalfWidthPunctuationNextToChinese() {
        #expect(TextCleanup.tidy("大家好,今天的會議?轉換率是3.2%,比預期低.", chinese: true) == "大家好，今天的會議？轉換率是3.2%，比預期低。")
        #expect(TextCleanup.tidy("Hello, world. 版本 1.5", chinese: true) == "Hello, world. 版本 1.5")
    }

    @Test func convertsSimplifiedToTraditional() {
        #expect(TextCleanup.toTraditional("我们讨论后台的发展") == "我們討論後台的發展")
    }

    @Test func removesPlaceholderForUndecodableBytes() {
        // 實測樣本：模型輸出「，」只吐出 EF BC 兩個位元組就接「我」，解碼後在「稿」與「我」之間多一個 U+FFFD。
        let bytes: [UInt8] = [0xE7, 0xA8, 0xBF, 0xEF, 0xBC, 0xE6, 0x88, 0x91]
        let decoded = String(decoding: bytes, as: UTF8.self)
        #expect(decoded == "稿\u{FFFD}我")
        #expect(TextCleanup.removingUndecodableBytes(decoded) == "稿我")
        #expect(TextCleanup.removingUndecodableBytes("設計稿週三可以給。") == "設計稿週三可以給。")
    }
}

@Suite struct WhisperRegionTests {
    @Test func mergesSameSpeakerAndPadsIntoSilenceOnly() {
        let turns = [
            SpeakerTurn(speaker: "講者 1", start: 1.0, end: 3.0),
            SpeakerTurn(speaker: "講者 1", start: 3.5, end: 5.0),  // 間隔 0.5 秒，併入上一段
            SpeakerTurn(speaker: "講者 2", start: 5.1, end: 8.0),  // 和前一段只隔 0.1 秒
            SpeakerTurn(speaker: "講者 1", start: 8.0, end: 8.2),  // 0.2 秒且和下一段隔 1.3 秒：不送
            SpeakerTurn(speaker: "講者 1", start: 9.5, end: 9.95),
        ]
        let regions = WhisperEngine.regions(from: turns, duration: 10)
        let expected = [
            AudioRegion(start: 0.8, end: 5.1, speaker: "講者 1"),
            AudioRegion(start: 5.0, end: 8.2, speaker: "講者 2"),
            AudioRegion(start: 9.3, end: 10, speaker: "講者 1"),
        ]
        #expect(regions.count == expected.count)
        for (actual, wanted) in zip(regions, expected) {
            #expect(actual.speaker == wanted.speaker)
            #expect(abs(actual.start - wanted.start) < 1e-9)
            #expect(abs(actual.end - wanted.end) < 1e-9)
        }
    }

    @Test func sameSpeakerTurnsCloseTogetherAreMergedBeforeDroppingShortOnes() {
        let turns = [
            SpeakerTurn(speaker: "講者 1", start: 8.0, end: 8.2),
            SpeakerTurn(speaker: "講者 1", start: 9.0, end: 9.95),
        ]
        let regions = WhisperEngine.regions(from: turns, duration: 10)
        #expect(regions.count == 1)
        #expect(abs(regions[0].start - 7.8) < 1e-9)
        #expect(regions[0].end == 10)
    }

    @Test func slicesWithinBounds() {
        let samples = [Float](repeating: 0, count: 16_000)
        #expect(WhisperEngine.slice(samples, region: AudioRegion(start: 0.5, end: 2, speaker: nil)).count == 8_000)
        #expect(WhisperEngine.slice(samples, region: AudioRegion(start: 2, end: 3, speaker: nil)).isEmpty)
    }
}

@Suite struct PipelineTests {
    @Test func uniqueFolderAddsCounterWhenTaken() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let date = Date(timeIntervalSince1970: 1_793_000_000)
        let first = TranscriptionPipeline.uniqueFolder(in: base, title: "會議", date: date)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        let second = TranscriptionPipeline.uniqueFolder(in: base, title: "會議", date: date)
        #expect(second.lastPathComponent == first.lastPathComponent + " (2)")
        #expect(first.lastPathComponent.wholeMatch(of: /\d{4}-\d{2}-\d{2} \d{4}-會議/) != nil)
        // 錄音檔名很長時仍然存得進去：最長的檔名結尾加上去不超過 255 位元組。
        let long = TranscriptionPipeline.uniqueFolder(in: base, title: String(repeating: "長", count: 85), date: date)
        #expect("\(long.lastPathComponent) (99)_時間軸.txt".utf8.count <= 255)
    }

    private struct PolishError: Error {}

    private func refine(
        in base: URL,
        polish: ((Transcript) async throws -> [PolishedParagraph]?)?,
        name: String
    ) async throws -> PipelineResult {
        try await TranscriptionPipeline.saveThenRefine(
            Transcript(
                sourceFileName: "錄音 3.m4a", engine: .fast, language: .zhTW, detectedLanguage: nil,
                audioDuration: 2, processingSeconds: 0, speakerDetection: false,
                segments: [TranscriptSegment(start: 0, end: 2, text: "今天開會")]
            ),
            originalName: "錄音 3", outputDirectory: base, started: Date(),
            polish: polish, name: { _, _ in (name, nil) }, onEvent: { _ in }
        )
    }

    private func temporaryBase() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("pipeline-\(UUID().uuidString)")
    }

    @Test func originalIsOnDiskBeforePolishingAndReplacedByNamedFolder() async throws {
        let base = temporaryBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let result = try await refine(in: base, polish: { transcript in
            // 潤飾開始時原稿必須已經在磁碟上。
            let folder = try #require(try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil).first)
            let text = try String(contentsOf: folder.appendingPathComponent("\(folder.lastPathComponent).txt"), encoding: .utf8)
            #expect(text.contains("今天開會"))
            return [PolishedParagraph(start: 0, end: 2, speaker: nil, original: "今天開會", polished: "今天開會。", didPolish: true)]
        }, name: "週會討論")
        // 最後只留用內容命名的那一份。
        #expect(try FileManager.default.contentsOfDirectory(atPath: base.path) == [result.outputFolder.lastPathComponent])
        #expect(result.outputFolder.lastPathComponent.hasSuffix("-週會討論"))
        #expect(result.files.contains { $0.lastPathComponent == "\(result.outputFolder.lastPathComponent)_潤飾.txt" })
    }

    @Test func keepsOriginalWhenPolishingFails() async throws {
        let base = temporaryBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let result = try await refine(in: base, polish: { _ in throw PolishError() }, name: "錄音 3")
        #expect(FileManager.default.fileExists(atPath: result.outputFolder.appendingPathComponent("\(result.outputFolder.lastPathComponent).txt").path))
        #expect(result.transcript.polished == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: base.path).count == 1)
    }

    @Test func stoppingDuringPolishingStillReturnsTheSavedOriginal() async throws {
        let base = temporaryBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let job = Task {
            try await refine(in: base, polish: { _ in
                try await Task.sleep(for: .seconds(60))
                return nil
            }, name: "不該用到的名稱")
        }
        while ((try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []).isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        job.cancel()
        let result = try await job.value
        #expect(result.outputFolder.lastPathComponent.hasSuffix("-錄音 3"))
        #expect(FileManager.default.fileExists(atPath: result.outputFolder.appendingPathComponent("\(result.outputFolder.lastPathComponent).json").path))
    }
}

@Suite struct LiveDraftTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("draft-\(UUID().uuidString)")

    private func makeDraft(startedAt: Date = Date(), translation: TranslationTarget? = nil) throws -> LiveDraft {
        try LiveDraft(in: directory, startedAt: startedAt, language: .zhTW, source: "麥克風", translation: translation)
    }

    @Test func skipsDraftInUseThenRecoversSegmentsAndPendingText() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date(timeIntervalSince1970: 1_793_000_000)
        var draft: LiveDraft? = try makeDraft(startedAt: start, translation: .en)
        try draft?.append(TranscriptSegment(start: 0, end: 5, text: "第一句"))
        try draft?.appendTranslation(of: "第一句", "First")
        try draft?.updateVolatile("還沒", now: start.addingTimeInterval(6))
        try draft?.updateVolatile("間隔太短不寫", now: start.addingTimeInterval(7))
        try draft?.updateVolatile("還沒定案", now: start.addingTimeInterval(9))
        #expect(LiveDraft.recoverable(in: directory).isEmpty)

        // 放掉草稿等於程式結束：系統解鎖。
        draft = nil
        let recovered = try #require(LiveDraft.recoverable(in: directory).first)
        #expect(recovered.segments.map(\.text) == ["第一句", "還沒定案"])
        #expect(recovered.segments.last?.start == 5)
        #expect(recovered.segments.last?.end == 9)
        #expect(recovered.startedAt == start)
        #expect(recovered.translation == .en)
        #expect(recovered.translations == ["第一句": "First"])
        recovered.discard()
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func finalizedTextReplacesPendingTextAndBrokenLastLineIsIgnored() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var draft: LiveDraft? = try makeDraft()
        try draft?.updateVolatile("暫定")
        try draft?.append(TranscriptSegment(start: 0, end: 5, text: "定案"))
        let url = try #require(draft?.url)
        draft = nil
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"segment":{"_0":{"te"#.utf8))
        try handle.close()
        #expect(LiveDraft.recoverable(in: directory).first?.segments.map(\.text) == ["定案"])
    }

    @Test func removesDraftWithoutText() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try makeDraft()
        #expect(LiveDraft.recoverable(in: directory).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }
}

@Suite struct TitlerTests {
    @Test func stripsPunctuationAndQuotes() {
        #expect(Titler.sanitized("「新產品上市時程與分工討論。」", chinese: true) == "新產品上市時程與分工討論")
        #expect(Titler.sanitized("新產品：上市時程/分工？", chinese: true) == "新產品上市時程分工")
    }

    @Test func keepsOnlyTheFirstLineAndJoinsChineseCharacters() {
        #expect(Titler.sanitized("週會 確認 設計稿\n以上是標題", chinese: true) == "週會確認設計稿")
        #expect(Titler.sanitized("AI 導入 進度回顧", chinese: true) == "AI 導入進度回顧")
    }

    @Test func capsLength() {
        let long = "這是一個超過十五個字一定會被截斷的會議標題"
        #expect(Titler.sanitized(long, chinese: true)?.count == Titler.maxChineseCharacters)
        let english = "Quarterly planning meeting about product launch timelines owners risks and budget"
        let cut = Titler.sanitized(english, chinese: false)
        #expect((cut?.count ?? 0) <= Titler.maxLatinCharacters)
        #expect(cut?.hasSuffix(" ") == false)
    }

    @Test func rejectsTooShortResults() {
        #expect(Titler.sanitized("會議", chinese: true) == nil)
        #expect(Titler.sanitized("。。", chinese: true) == nil)
    }

    @Test func excerptSamplesAcrossLongTranscripts() {
        let sentences = (0..<200).map { "第\($0)句" + String(repeating: "字", count: 20) }
        let text = Titler.excerpt(from: sentences, limit: 500)
        #expect(text.count <= 500)
        #expect(text.hasPrefix("第0句"))
        // 不只取開頭：抽樣要涵蓋到後段。
        #expect(text.contains("第1") && text.split(separator: "\n").count > 5)
        let picked = text.split(separator: "\n").compactMap { Int($0.dropFirst().prefix { $0.isNumber }) }
        #expect((picked.last ?? 0) > 100)
    }

    @Test func excerptKeepsShortTranscriptsWhole() {
        #expect(Titler.excerpt(from: ["大家早", "  ", "開始開會"], limit: 1500) == "大家早\n開始開會")
    }
}

@Suite struct ModelLocationTests {
    @Test func allModelsLiveUnderLisvoFolder() {
        #expect(ModelLocations.whisper.path.hasSuffix("Application Support/Lisvo/Models/Whisper"))
        #expect(ModelLocations.diarization.path.hasSuffix("Application Support/Lisvo/Models/Diarization"))
        #expect(WhisperModelStore.modelsDirectory == ModelLocations.whisper)
    }

    @Test func whisperMarkerStoresPathRelativeToModelsFolder() {
        let inside = WhisperModelStore.modelsDirectory
            .appendingPathComponent("models/argmaxinc/whisperkit-coreml/openai_whisper-large-v3-v20240930")
        #expect(WhisperModelStore.relativePath(of: inside) == "models/argmaxinc/whisperkit-coreml/openai_whisper-large-v3-v20240930")
        // 不在模型資料夾裡時保留完整路徑，讀回來時才找得到。
        #expect(WhisperModelStore.relativePath(of: URL(fileURLWithPath: "/tmp/whisper")) == "/tmp/whisper")
    }
}

@Suite struct InboxTests {
    private func makeFolders() throws -> InboxFolders {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-\(UUID().uuidString)")
        let folders = InboxFolders(root: root)
        try folders.createIfNeeded()
        return folders
    }

    @Test func folderLayout() {
        let folders = InboxFolders(root: URL(fileURLWithPath: "/x/Lisvo"))
        #expect(folders.inbox.path == "/x/Lisvo/收件")
        #expect(folders.processed.path == "/x/Lisvo/已處理")
        #expect(folders.transcripts.path == "/x/Lisvo/逐字稿")
    }

    @Test func fileIsReadyOnlyAfterSizeStaysTheSame() throws {
        let folders = try makeFolders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        let file = folders.inbox.appendingPathComponent("會議.m4a")
        try Data(repeating: 1, count: 100).write(to: file)

        var scanner = InboxScanner()
        #expect(scanner.readyFiles(in: folders.inbox).isEmpty) // 第一次只記下大小
        // 還在寫入：大小變了，不能處理。
        try Data(repeating: 1, count: 200).write(to: file)
        #expect(scanner.readyFiles(in: folders.inbox).isEmpty)
        // 大小穩定：可以處理。
        #expect(scanner.readyFiles(in: folders.inbox).map(\.lastPathComponent) == ["會議.m4a"])
    }

    @Test func ignoresHiddenEmptyAndNonMediaFiles() throws {
        let folders = try makeFolders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        try Data([1]).write(to: folders.inbox.appendingPathComponent(".DS_Store"))
        try Data([1]).write(to: folders.inbox.appendingPathComponent("筆記.txt"))
        try Data().write(to: folders.inbox.appendingPathComponent("空的.m4a"))
        try Data([1]).write(to: folders.inbox.appendingPathComponent("錄音.m4a"))

        var scanner = InboxScanner()
        _ = scanner.readyFiles(in: folders.inbox)
        #expect(scanner.readyFiles(in: folders.inbox).map(\.lastPathComponent) == ["錄音.m4a"])
    }

    @Test func placeholderNames() {
        #expect(InboxScanner.placeholderTarget(of: ".會議.m4a.icloud") == "會議.m4a")
        #expect(InboxScanner.placeholderTarget(of: "會議.m4a") == nil)
        #expect(InboxScanner.placeholderTarget(of: ".DS_Store") == nil)
        #expect(InboxScanner.placeholderTarget(of: "..icloud") == nil)
    }

    @Test func markProcessedNeverOverwrites() throws {
        let folders = try makeFolders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        for _ in 0..<2 {
            try Data([1]).write(to: folders.inbox.appendingPathComponent("新錄音.m4a"))
            try folders.markProcessed(folders.inbox.appendingPathComponent("新錄音.m4a"))
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: folders.processed.path).sorted()
        #expect(names == ["新錄音 (2).m4a", "新錄音.m4a"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folders.inbox.path).isEmpty)
    }

    @Test func supportedMedia() {
        #expect(SupportedMedia.isSupported(URL(fileURLWithPath: "/a/b.m4a")))
        #expect(SupportedMedia.isSupported(URL(fileURLWithPath: "/a/b.mov")))
        #expect(!SupportedMedia.isSupported(URL(fileURLWithPath: "/a/b.txt")))
    }
}

@Suite struct LiveTranscriberTests {
    @Test func dropsPunctuationCarriedOverFromPreviousSentence() {
        #expect(LiveTranscriber.dropLeadingPunctuation("。嗯，那你覺得") == "嗯，那你覺得")
        #expect(LiveTranscriber.dropLeadingPunctuation("， 好的。") == "好的。")
        #expect(LiveTranscriber.dropLeadingPunctuation("。") == "")
        #expect(LiveTranscriber.dropLeadingPunctuation("大家好。") == "大家好。")
    }
}

@Suite struct LiveTranslationTests {
    @Test func splitsChineseSentencesAndKeepsUnfinishedPart() {
        let result = SentenceSplitter.split("大家好，今天討論預算。你覺得呢？我認為主要是")
        #expect(result.complete == ["大家好，今天討論預算。", "你覺得呢？"])
        #expect(result.remainder == "我認為主要是")
    }

    @Test func englishPeriodRules() {
        let result = SentenceSplitter.split("Revenue grew 3.2 percent. The U.S. team agrees. Next")
        #expect(result.complete == ["Revenue grew 3.2 percent.", "The U.S. team agrees."])
        #expect(result.remainder == "Next")
    }

    @Test func closingQuoteStaysWithSentence() {
        let result = SentenceSplitter.split("他說：「好的。」然後")
        #expect(result.complete == ["他說：「好的。」"])
        #expect(result.remainder == "然後")
    }

    @Test func punctuationOnlyIsNotASentence() {
        #expect(SentenceSplitter.split("。！").complete.isEmpty)
        #expect(SentenceSplitter.allSentences("好。還沒講完") == ["好。", "還沒講完"])
    }

    @Test func exportJoinsSentenceTranslationsPerSegment() {
        let segments = [
            TranscriptSegment(start: 3, end: 10, text: "大家好。今天開會", speaker: nil),
            TranscriptSegment(start: 12, end: 20, text: "沒問題。", speaker: nil),
        ]
        let cache = ["大家好。": "Hello everyone.", "今天開會": "We meet today", "沒問題。": ""]
        let text = LiveTranslationExport.text(segments: segments, cache: cache, target: .en)
        #expect(text == "[00:00:03] Hello everyone. We meet today\n[00:00:12] （翻譯失敗）\n")
        // 還有句子沒翻好時標示未翻譯，不默默漏掉。
        let missing = LiveTranslationExport.text(segments: segments, cache: [:], target: .en)
        #expect(missing.hasPrefix("[00:00:03] （未翻譯）"))
    }

    @Test func clauseModeBreaksAtCommasAndColons() {
        let result = SentenceSplitter.split("大家好，今天的會議主要是：預算、時程。還有", at: .clause)
        #expect(result.complete == ["大家好，", "今天的會議主要是：", "預算、時程。"])
        #expect(result.remainder == "還有")
        // 預設的整句模式不受影響。
        #expect(SentenceSplitter.split("大家好，今天開會。").complete == ["大家好，今天開會。"])
    }

    @Test func clauseModeKeepsNumbersAndTimesTogether() {
        let result = SentenceSplitter.split("Well, we spent 1,000 dollars at 10:30, and then", at: .clause)
        #expect(result.complete == ["Well,", "we spent 1,000 dollars at 10:30,"])
        #expect(result.remainder == "and then")
    }

    @Test func unfinishedTextNeedsEnoughLength() {
        #expect(!UnfinishedTranslationPolicy.isLongEnough("請工程團隊先做效能", language: .zhTW))
        #expect(UnfinishedTranslationPolicy.isLongEnough("請工程團隊先做效能優化報名的名單", language: .zhTW))
        #expect(!UnfinishedTranslationPolicy.isLongEnough("we need the engineering team", language: .en))
        #expect(UnfinishedTranslationPolicy.isLongEnough("we need the engineering team to fix it before", language: .en))
    }

    @Test func sameLanguageIsSkipped() {
        #expect(TranscriptionLanguage.zhTW.isSameLanguage(as: .zhHant))
        #expect(TranscriptionLanguage.yue.isSameLanguage(as: .zhHant))
        #expect(!TranscriptionLanguage.en.isSameLanguage(as: .zhHant))
        #expect(!TranscriptionLanguage.auto.isSameLanguage(as: .en))
    }
}

@Suite struct BilingualMergeTests {
    /// 英文辨識器的一句：每個字的文字、開始時間、信心。字的結束時間取下一個字的開始。
    func sentence(_ words: [(String, Double, Double)], end: Double) -> EnglishSentence? {
        let scored = words.enumerated().map { index, word in
            let wordEnd = index + 1 < words.count ? words[index + 1].1 : end
            return (word: TimedWord(text: word.0, start: word.1, end: wordEnd), confidence: word.2)
        }
        return EnglishSentence(words: scored)
    }

    @Test func finalSegmentSwapsGarbledEnglishByTime() throws {
        // 中文辨識器把整句英文聽成亂碼（實測資料簡化）。
        let words = [
            TimedWord(text: "預算", start: 2.9, end: 3.2),
            TimedWord(text: "。 ", start: 3.3, end: 3.5),
            TimedWord(text: "I ", start: 3.6, end: 3.7),
            TimedWord(text: "thinke ", start: 3.7, end: 4.3),
            TimedWord(text: "shoudanist ", start: 4.3, end: 6.6),
            TimedWord(text: "month.", start: 6.6, end: 8.5),
            TimedWord(text: "好", start: 8.6, end: 8.8),
            TimedWord(text: "那", start: 8.8, end: 9.0),
        ]
        let segment = TranscriptSegment(start: 2.9, end: 9.0, text: "預算。 I thinke shoudanist month.好那", words: words)
        let english = try #require(sentence([(" I", 3.7, 0.92), (" think", 4.0, 0.96), (" we", 4.1, 0.98), (" should", 4.3, 0.99), (" focus.", 4.4, 0.9)], end: 8.4))

        let merged = BilingualMerge.merge(segment, english: [english])
        #expect(merged.text == "預算。 I think we should focus. 好那")
        #expect(TextCleanup.tidy(merged.text, chinese: true) == "預算。I think we should focus. 好那")
        #expect(merged.words.map(\.text) == ["預算", "。 ", " I", " think", " we", " should", " focus.", "好", "那"])
        #expect(merged.id == segment.id)
    }

    @Test func lowConfidenceEnglishKeepsChineseResult() throws {
        // 實測「這個 project 的 deadline 是下禮拜五…」交給英文辨識器的結果：中文被聽成拼音，信心很低。
        let english = try #require(sentence([
            ("Took", 0.0, 0.03), (" a", 0.4, 0.31), (" project,", 0.5, 0.74), (" the", 1.3, 0.91), (" deadline,", 1.3, 0.75),
            (" Shi", 2.2, 0.48), (" Shali", 2.5, 0.24), (" Bai", 2.7, 0.54), (" Wu,", 3.2, 0.20), (" Women", 3.7, 0.23),
            (" Yao", 4.1, 0.37), (" Xiang,", 4.3, 0.30), (" client", 5.0, 0.91), (" confirm", 5.3, 0.93), (" budget,", 6.0, 0.72),
            (" Yang", 7.0, 0.58), (" Ho", 7.3, 0.14), (" marketing", 7.5, 0.93), (" team,", 8.2, 0.50), (" Hui", 8.8, 0.50),
            (" Jiang,", 9.1, 0.03), (" big", 9.4, 0.22), (" proposal,", 9.7, 0.72), (" Tang", 10.7, 0.05), (" Jang,", 11.0, 0.08),
            (" okay,", 11.6, 0.02), (" Ma.", 11.8, 0.36),
        ], end: 12.0))
        #expect(english.confidence < BilingualMerge.minimumConfidence)
        // 頭尾信心低的字去掉了。
        #expect(english.text.hasPrefix("project,"))
        #expect(english.text.hasSuffix("proposal,"))

        let words = [
            TimedWord(text: "這", start: 0.0, end: 0.2), TimedWord(text: "個 ", start: 0.2, end: 0.3),
            TimedWord(text: "project", start: 0.3, end: 1.1), TimedWord(text: "的 ", start: 1.1, end: 1.3),
            TimedWord(text: "Client ", start: 4.6, end: 5.4), TimedWord(text: "conformbroget", start: 5.4, end: 6.8),
            TimedWord(text: "然", start: 6.8, end: 7.1),
        ]
        let segment = TranscriptSegment(start: 0, end: 7.1, text: "這個 project的 Client conformbroget然", words: words)
        #expect(BilingualMerge.merge(segment, english: [english]) == segment)
        #expect(BilingualMerge.merge(volatile: "我們要先跟 Client conformbroget然後", english: [english]) == "我們要先跟 Client conformbroget然後")
    }

    @Test func punctuationOnlyEnglishIsDropped() {
        // 實測英文辨識器聽一段純中文，有時只吐出一串信心幾乎是 0 的逗號。
        #expect(sentence([(" ,", 8.0, 0.01), (" ,", 8.8, 0.01), (" ,", 9.1, 0.01)], end: 9.3) == nil)
    }

    @Test func volatileTextSwapsEachGarbledStretchInOrder() throws {
        // 暫定文字沒有逐字時間，靠字母順序比對；兩段亂碼各自對到自己那句，不會被前一段搶走。
        let first = try #require(sentence([("I think we should focus on the marketing plan 1st because the launch is next month.", 3.7, 0.9)], end: 8.8))
        let second = try #require(sentence([("Sure, I will send the draft to everyone by Friday.", 12.4, 0.93)], end: 14.9))
        let text = "今天的會議我們先討論下一季的預算。I thinkedanirst bcauseh lanchs next month好那行銷的部分請你下週提出來。Sureliveyoneriday"
        let merged = TextCleanup.tidy(BilingualMerge.merge(volatile: text, english: [first, second]), chinese: true)
        #expect(merged == "今天的會議我們先討論下一季的預算。I think we should focus on the marketing plan 1st because the launch is next month. 好那行銷的部分請你下週提出來。Sure, I will send the draft to everyone by Friday.")
    }

    @Test func volatileTextKeepsShortEnglishWordsInChinese() throws {
        // 同一時段有一句真的英文，但中文句子裡的「Marketing team」不能被它換掉。
        let english = try #require(sentence([("Sure, I will send the draft to everyone by Friday.", 12.4, 0.93)], end: 14.9))
        let text = "然後 Marketing team會準備 preposal大家 OK嗎？"
        #expect(BilingualMerge.merge(volatile: text, english: [english]) == text)
    }

    @Test func directionFollowsChineseCharacterCount() {
        #expect(BilingualText.isChinese("這個 project 的 deadline"))
        #expect(!BilingualText.isChinese("I think we should focus."))
        #expect(!BilingualText.isChinese("OK 好"))
        #expect(TranslationTarget.bilingual.resolved(for: "大家好，") == .en)
        #expect(TranslationTarget.bilingual.resolved(for: "Thank you.") == .zhHant)
        #expect(TranslationTarget.ja.resolved(for: "Thank you.") == .ja)
    }

    @Test func bilingualOptionOnlyWhenListeningToChinese() {
        #expect(TranslationTarget.bilingual.isAvailable(listening: .zhTW))
        #expect(!TranslationTarget.bilingual.isAvailable(listening: .en))
        #expect(!TranslationTarget.bilingual.isAvailable(listening: .ja))
        #expect(TranslationTarget.bilingual.directions(listening: .zhTW).count == 2)
        #expect(TranslationTarget.bilingual.directions(listening: .en).isEmpty)
        #expect(!TranslationTarget.zhHant.isAvailable(listening: .zhTW))
        #expect(TranslationTarget.en.directions(listening: .zhTW) == [.en: Locale.Language(identifier: "zh-Hant")])
    }

    @Test func bilingualJoinSpacesOnlyAroundLatinText() {
        #expect(TranslationTarget.bilingual.join(["Hello.", "你好。", "謝謝。", "", "Thanks."]) == "Hello. 你好。謝謝。 Thanks.")
        #expect(TranslationTarget.zhHant.join(["你好。", "謝謝。"]) == "你好。謝謝。")
        #expect(TranslationTarget.en.join(["Hello.", "", "Thanks."]) == "Hello. Thanks.")
    }
}

@Suite struct BilingualLiveMergerTests {
    final class EventLog: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [LiveEvent] = []
        func append(_ event: LiveEvent) { lock.withLock { stored.append(event) } }
        var finalized: [String] {
            lock.withLock {
                stored.compactMap { if case .finalized(let segment) = $0 { segment.text } else { nil } }
            }
        }
        var lastVolatile: String? {
            lock.withLock {
                stored.compactMap { if case .volatile(let text) = $0 { text } else { nil } }.last
            }
        }
    }

    let garbled = TranscriptSegment(
        start: 0, end: 5,
        text: "好。 I thinke so",
        words: [
            TimedWord(text: "好", start: 0, end: 0.5), TimedWord(text: "。 ", start: 0.5, end: 1),
            TimedWord(text: "I ", start: 1, end: 1.5), TimedWord(text: "thinke ", start: 1.5, end: 3), TimedWord(text: "so", start: 3, end: 5),
        ]
    )

    func english() -> EnglishSentence? {
        EnglishSentence(words: [
            (TimedWord(text: " I", start: 1.1, end: 1.5), 0.95),
            (TimedWord(text: " think", start: 1.5, end: 3), 0.95),
            (TimedWord(text: " so.", start: 3, end: 4.9), 0.9),
        ])
    }

    @Test func holdsChineseFinalUntilEnglishCatchesUp() async throws {
        let log = EventLog()
        let merger = BilingualLiveMerger(onEvent: log.append, tidy: { TextCleanup.tidy($0, chinese: true) })
        await merger.chineseFinal(garbled)
        // 英文還沒定案到這段結尾：先當暫定文字顯示，不送定案。
        #expect(log.finalized.isEmpty)
        #expect(log.lastVolatile == "好。I thinke so")

        await merger.englishFinal(try #require(english()), end: 4.9)
        #expect(log.finalized == ["好。I think so."])
        #expect(log.lastVolatile == "")
        #expect(await merger.finish().map(\.text) == ["好。I think so."])
    }

    @Test func releasesAfterWaitingWhenEnglishNeverCatchesUp() async throws {
        let log = EventLog()
        let merger = BilingualLiveMerger(onEvent: log.append, tidy: { TextCleanup.tidy($0, chinese: true) })
        await merger.chineseFinal(garbled)
        // 先等過保留時間，再最多多等 3 秒：整套測試同時載入字庫時，計時器可能晚一點才觸發。
        try await Task.sleep(for: BilingualLiveMerger.finalHold)
        let deadline = ContinuousClock.now + .seconds(3)
        while log.finalized.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        // 等太久就照中文辨識的結果送出，不卡住字幕。
        #expect(log.finalized == ["好。I thinke so"])
        #expect(await merger.finish().map(\.text) == ["好。I thinke so"])
    }
}

/// 中文校正用真正的字庫測，句子都是自己編的。
@Suite struct ChineseFormCorrectorTests {
    let lexicon = ChineseLexicon.shared

    @Test func lexiconLoadsFromBundle() throws {
        let lexicon = try #require(lexicon)
        #expect(lexicon.score(of: "只是") != nil)
        #expect(lexicon.score(of: "隻是") == nil)
        #expect(lexicon.readings(of: "銀行") == ["ㄧㄣˊ", "ㄏㄤˊ"])
        #expect(lexicon.words(forReading: "ㄈㄣ-ㄌㄨˋ").map(\.word).contains("分錄"))
        #expect(lexicon.contextProbability(previous: "一", current: "一來") > 0)
        #expect(lexicon.contextProbability(previous: "不存在的詞", current: "一來") == 0)
    }

    @Test func fixesWrongCharacterForms() {
        #expect(ChineseFormCorrector.correct("我隻是想問一下", lexicon: lexicon) == "我只是想問一下")
        #expect(ChineseFormCorrector.correct("資料放在上麵的表格", lexicon: lexicon) == "資料放在上面的表格")
        #expect(ChineseFormCorrector.correct("等一下迴到這裏", lexicon: lexicon) == "等一下回到這裡")
        #expect(ChineseFormCorrector.correct("這個係統要特別註意", lexicon: lexicon) == "這個系統要特別注意")
        #expect(ChineseFormCorrector.correct("先把錶格填好再製定流程", lexicon: lexicon) == "先把表格填好再制定流程")
        #expect(ChineseFormCorrector.correct("申請新的賬號要付三韆元", lexicon: lexicon) == "申請新的帳號要付三千元")
    }

    @Test func undoesIcuConversionOfTraditionalText() {
        // ICU 簡轉繁會把本來就對的「了解」「干擾」轉成「瞭解」「乾擾」。
        #expect(ChineseFormCorrector.correct("我想先瞭解一下", lexicon: lexicon) == "我想先了解一下")
        #expect(ChineseFormCorrector.correct("不要乾擾他", lexicon: lexicon) == "不要干擾他")
    }

    @Test func keepsCorrectUsages() {
        for text in ["我家養了一隻貓", "中午去吃麵", "他比以前聰明了", "這個預估不準", "大家都很明瞭", "台灣的颱風"] {
            #expect(ChineseFormCorrector.correct(text, lexicon: lexicon) == text)
        }
    }

    @Test func reportsChangesWithoutChangingLength() {
        let result = ChineseFormCorrector.corrections(in: "後麵隻有一個", lexicon: lexicon)
        #expect(result.text == "後面只有一個")
        #expect(result.changes.map(\.offset) == [1, 2])
        #expect(result.text.count == "後麵隻有一個".count)
    }

    @Test func correctsTimedWordsTogether() {
        let segment = TranscriptSegment(start: 0, end: 1, text: "我隻是說", words: [
            TimedWord(text: "我", start: 0, end: 0.2),
            TimedWord(text: "隻是", start: 0.2, end: 0.6),
            TimedWord(text: "說", start: 0.6, end: 1),
        ])
        let corrected = TextCleanup.correctingForms(segment, language: .zhTW)
        #expect(corrected.text == "我只是說")
        #expect(corrected.words.map(\.text) == ["我", "只是", "說"])
    }

    @Test func leavesCantoneseAndOtherLanguagesAlone() {
        // 粵語的「係」「隻」是對的字。
        #expect(TextCleanup.correctingForms("佢係我朋友，有隻貓", language: .yue) == "佢係我朋友，有隻貓")
        #expect(TextCleanup.correctingForms("隻是", language: .en) == "隻是")
    }
}

@Suite struct ChineseHomophoneTests {
    let lexicon = ChineseLexicon.shared!

    @Test func readingsFollowTheWord() {
        // 「行」在「銀行」讀 ㄏㄤˊ，在「行動」讀 ㄒㄧㄥˊ。
        let bank = ChineseHomophoneCandidates.readings(of: Array("去銀行"), lexicon: lexicon)
        #expect(bank.readings[2] == "ㄏㄤˊ")
        let action = ChineseHomophoneCandidates.readings(of: Array("採取行動"), lexicon: lexicon)
        #expect(action.readings[2] == "ㄒㄧㄥˊ")
        #expect(action.wordEnds == [2, 4])
    }

    @Test func similarReadingsAreListeningMistakesNotKeyboardNeighbours() {
        let similar = Set(ChineseHomophoneCandidates.similarReadings(to: "ㄓㄨㄣˇ", lexicon: lexicon))
        #expect(similar.contains("ㄗㄨㄣˇ"))   // 捲舌與否
        #expect(similar.contains("ㄓㄨㄥˇ"))   // ㄣ／ㄥ
        #expect(similar.contains("ㄓㄨㄣ"))    // 聲調
        #expect(!similar.contains("ㄓㄨㄣˇ"))
        #expect(!similar.contains("ㄔㄨㄣˇ"))  // 鍵盤相鄰、但聽起來不像
        let fan = Set(ChineseHomophoneCandidates.similarReadings(to: "ㄈㄢˋ", lexicon: lexicon))
        #expect(fan.contains("ㄏㄢˋ"))
    }

    @Test func listsSameSoundingSentencesWithOriginalIncluded() {
        let sentences = ChineseHomophoneCandidates.selectableSentences(for: "這筆分路要先和銷", lexicon: lexicon)
        #expect(sentences.contains("這筆分路要先和銷"))
        #expect(sentences.contains { $0.contains("分錄") })
        #expect(sentences.contains { $0.contains("核銷") })
        #expect(sentences.count <= ChineseHomophoneCandidates.maximumSentences)
        #expect(sentences.allSatisfy { $0.count == "這筆分路要先和銷".count })
    }

    @Test func applicableChangesAreSmallAndAvoidFunctionWords() {
        #expect(ChineseHomophoneCandidates.isApplicable("這筆分錄要先核銷", original: "這筆分路要先和銷"))
        #expect(!ChineseHomophoneCandidates.isApplicable("跑得很快", original: "跑的很快"))
        #expect(!ChineseHomophoneCandidates.isApplicable("我在說一次", original: "我再說一次"))
        #expect(!ChineseHomophoneCandidates.isApplicable("惡法的部分", original: "呃法的部分"))
        #expect(!ChineseHomophoneCandidates.isApplicable("一二三四", original: "壹貳參肆"))
        #expect(!ChineseHomophoneCandidates.isApplicable("原句", original: "原句"))
    }

    @Test func onlyChangesCharactersThatDidNotFormCommonWords() {
        let check = { (text: String, original: String) in
            ChineseHomophoneCandidates.formsWordsWhereOriginalDidNot(text, original: original, lexicon: lexicon)
        }
        // 「同整」組不成詞，「統整」是詞：像聽錯。
        #expect(check("先統整資料", "先同整資料"))
        // 「分路」是罕用詞，可以換成「分錄」。
        #expect(check("這筆分錄", "這筆分路"))
        // 「暴增」是常用詞，不換成另一個寫法。
        #expect(!check("人數爆增", "人數暴增"))
        // 換了也組不成詞，字庫沒有證據。
        #expect(!check("輸在桌上", "書在桌上"))
    }

    @Test func keepsInterchangeableFormsOfTheOriginal() {
        #expect(ChineseHomophoneCandidates.restoringOriginalForms(in: "下周開會", original: "下週開會") == "下週開會")
    }

    @Test func voteNeedsBothOrdersToAgree() {
        let decide = { (first: String?, second: String?) in
            ChineseHomophoneCandidates.decide(original: "原", first: first, second: second)
        }
        #expect(decide("乙", "乙") == "乙")
        #expect(decide("甲", "乙") == "原")
        #expect(decide("甲", "原") == "原")
        #expect(decide("甲", nil) == "原")
        #expect(decide(nil, nil) == "原")
    }

    @Test func splitsLongRunsAtWordBoundaries() {
        let text = "好的，" + String(repeating: "我們今天討論", count: 7) + "OK"
        let clauses = Polisher.clauses(in: Array(text), lexicon: lexicon)
        #expect(clauses.first == 0..<2)
        #expect(clauses.dropFirst().first?.lowerBound == 3)
        #expect(clauses.allSatisfy { $0.count <= Polisher.maximumClauseLength })
        #expect(clauses.last?.upperBound == text.count - 2)
        // 切開的位置在詞的邊界，不會把「我們」「今天」「討論」切成兩半。
        #expect(clauses.dropFirst().allSatisfy { piece in
            ["我們", "今天", "討論"].contains { String(Array(text)[piece]).hasPrefix($0) }
        })
    }

    @Test func parsesModelAnswer() {
        #expect(AppleSentenceChooser.parseSelection(" 2。", count: 3) == 1)
        #expect(AppleSentenceChooser.parseSelection("4", count: 3) == nil)
        #expect(AppleSentenceChooser.parseSelection("第二句", count: 3) == nil)
    }

    /// 假模型：選指定的句子（選項前面會附前文，所以比對結尾）；沒有就不選。
    struct PickContaining: SentenceChooser {
        let target: String
        func chooseSentence(from sentences: [String]) async throws -> Int? {
            sentences.firstIndex { $0.hasSuffix(target) }
        }
    }

    /// 假模型：永遠選第一個，模擬偏好固定位置的模型。
    struct AlwaysFirst: SentenceChooser {
        func chooseSentence(from sentences: [String]) async throws -> Int? { 0 }
    }

    struct Refuses: SentenceChooser {
        struct Failure: Error {}
        func chooseSentence(from sentences: [String]) async throws -> Int? { throw Failure() }
    }

    @Test func appliesWhenModelConfirmsLexiconsFirstChoice() async throws {
        let text = "好，這次的成機不錯。"
        let fixed = try await Polisher.correctHomophones(in: text, lexicon: lexicon, chooser: PickContaining(target: "這次的成績不錯"))
        #expect(fixed == "好，這次的成績不錯。")
    }

    @Test func ignoresModelChoicesTheLexiconDoesNotRankFirst() async throws {
        // 模型兩次都選「乘機」，但字庫排名第一的是「成績」：不改。
        let text = "這次的成機不錯"
        #expect(try await Polisher.correctHomophones(in: text, lexicon: lexicon, chooser: PickContaining(target: "這次的乘機不錯")) == text)
    }

    @Test func leavesRareWordsAloneEvenIfModelAgrees() async throws {
        // 「核銷」「分錄」在字庫裡是罕用詞，實測罕用詞的改動常是把對的字換掉，所以不改。
        let text = "這筆分路要先和銷"
        #expect(try await Polisher.correctHomophones(in: text, lexicon: lexicon, chooser: PickContaining(target: "這筆分路要先核銷")) == text)
    }

    @Test func leavesShortFragmentsAlone() async throws {
        #expect(try await Polisher.correctHomophones(in: "成機。", lexicon: lexicon, chooser: PickContaining(target: "成績")) == "成機。")
    }

    @Test func keepsOriginalWhenModelFailsOrOnlyFollowsPosition() async throws {
        let text = "這次的成機不錯"
        #expect(try await Polisher.correctHomophones(in: text, lexicon: lexicon, chooser: Refuses()) == text)
        // 永遠選第一個的模型，正反兩次選到的是不同句子，不改。
        #expect(try await Polisher.correctHomophones(in: text, lexicon: lexicon, chooser: AlwaysFirst()) == text)
    }

    @Test func selectionPolishKeepsTimelineAndMarksParagraphs() async throws {
        let transcript = Transcript(
            sourceFileName: "a.m4a", engine: .fast, language: .zhTW, detectedLanguage: "zh-TW",
            audioDuration: 4, processingSeconds: 0, speakerDetection: true,
            segments: [
                TranscriptSegment(start: 0, end: 2, text: "他的工作態度很認針", speaker: "講者 1"),
                TranscriptSegment(start: 2, end: 4, text: "好", speaker: "講者 2"),
            ])
        let paragraphs = try await Polisher.polishBySelection(
            transcript, lexicon: lexicon, chooser: PickContaining(target: "他的工作態度很認真")) { _ in }
        #expect(paragraphs.count == 2)
        #expect(paragraphs[0].original == "他的工作態度很認針")
        #expect(paragraphs[0].polished == "他的工作態度很認真")
        #expect(paragraphs[1].polished == "好")
        #expect(paragraphs.allSatisfy { $0.didPolish })
    }
}

@Suite struct ChinesePolishRulesTests {
    let lexicon = ChineseLexicon.shared!

    func clean(_ text: String, afterQuestion: Bool = false) -> String {
        FillerCleanup.clean(text, lexicon: lexicon, afterQuestion: afterQuestion).text
    }

    @Test func removesIsolatedFillers() {
        #expect(clean("嗯，我們先看第一頁。") == "我們先看第一頁。")
        #expect(clean("好，呃，那我們開始。") == "好，那我們開始。")
        // 被刪的口頭禪後面是句號：前一句的逗號換成句號，句子不會以逗號結尾。
        #expect(clean("我說完了，嗯。") == "我說完了。")
        #expect(clean("我說完了，嗯") == "我說完了")
        #expect(clean("嗯嗯。") == "")
    }

    @Test func keepsFillersAfterQuestions() {
        // 前一句是問句時，「嗯」常是回答，保留。
        #expect(clean("明天有空嗎？嗯，我晚點回你。") == "明天有空嗎？嗯，我晚點回你。")
        #expect(clean("嗯，好的。", afterQuestion: true) == "嗯，好的。")
        #expect(clean("嗯，好的。") == "好的。")
        #expect(FillerCleanup.endsWithQuestion("明天有空嗎？ "))
        #expect(!FillerCleanup.endsWithQuestion("明天有空。"))
    }

    @Test func keepsFillersInsideSentencesAndOtherWords() {
        // 不在標點之間的不刪；「啊」「那個」「就是」不動；被引用的不刪。
        #expect(clean("我們嗯先看第一頁") == "我們嗯先看第一頁")
        #expect(clean("啊，那個，就是這樣。") == "啊，那個，就是這樣。")
        #expect(clean("他只回了「嗯」。") == "他只回了「嗯」。")
    }

    @Test func collapsesRepeatedCharacters() {
        #expect(clean("我我我想問一下") == "我想問一下")
        #expect(clean("對對對，沒錯") == "對，沒錯")
        // 疊字詞留兩個字，笑聲不收。
        #expect(clean("謝謝謝謝大家") == "謝謝大家")
        #expect(clean("哈哈哈哈") == "哈哈哈哈")
        // 兩個字的重複不收，英文與數字不收。
        #expect(clean("好好休息") == "好好休息")
        #expect(clean("編號 1112 號") == "編號 1112 號")
    }

    @Test func fillerOnlySentences() {
        #expect(FillerCleanup.isFillerOnly("嗯"))
        #expect(FillerCleanup.isFillerOnly("呃，嗯。"))
        #expect(!FillerCleanup.isFillerOnly("嗯好"))
        #expect(!FillerCleanup.isFillerOnly("。"))
    }

    @Test func takesAllPunctuationWhenTextIsUnchanged() throws {
        let input = "我們下週再開會報名的名單我再確認"
        let merged = try #require(PunctuationRestorer.merge("我們下週再開會，報名的名單，我再確認。", into: input))
        #expect(merged.text == "我們下週再開會，報名的名單，我再確認。")
        #expect(merged.exact)
    }

    @Test func rescuesPunctuationWhereTextMatches() throws {
        let input = "我們下週再開會報名的名單我再確認"
        // 模型改了一個字（週→周）、刪了一個字或補了一個字：字照原文，相同片段裡的標點照收。
        for output in ["我們下周再開會，報名的名單，我再確認。", "我們下週開會，報名的名單，我再確認。",
                       "我們下週再開會，報名的名單，我會再確認。"] {
            let merged = try #require(PunctuationRestorer.merge(output, into: input))
            #expect(!merged.exact)
            #expect(PunctuationRestorer.skeleton(merged.text) == PunctuationRestorer.skeleton(input))
            #expect(merged.text.hasPrefix("我們下週再開會，報名的名單"))
            #expect(merged.text.hasSuffix("確認。"))
        }
        // 字不同的地方前後一個字內不插：「周」後面的逗號不收。
        let near = try #require(PunctuationRestorer.merge("我們下周，再開會，報名的名單我再確認", into: input))
        #expect(near.text == "我們下週再開會，報名的名單我再確認")
    }

    @Test func rejectsRewrittenOrRefusedOutput() {
        let input = "我們下週再開會報名的名單我再確認"
        // 大量刪字或截斷、大量加字、拒答、改寫：整段丟掉。
        #expect(PunctuationRestorer.merge("我們下週再開會。", into: input) == nil)
        #expect(PunctuationRestorer.merge("我們下週再開會，報名的名單，我再確認。另外記得把上次的會議紀錄寄給大家。", into: input) == nil)
        #expect(PunctuationRestorer.merge("抱歉，我無法處理這個請求。", into: input) == nil)
        #expect(PunctuationRestorer.merge("下週開會前，我會先確認名單有誰報名。", into: input) == nil)
    }

    @Test func keepsOriginalSpacingAndPunctuation() throws {
        // 只插入模型加的斷句標點：原文的空白與標點照舊，模型加的空白、引號不收。
        let input = "這個 App 很好用我們下週上線，大家準備"
        let merged = try #require(PunctuationRestorer.merge("「這個App很好用。我們下週上線。大家準備。」", into: input))
        #expect(merged.text == "這個 App 很好用。我們下週上線，大家準備。")
    }

    @Test func alignsCharacters() {
        let mapping = PunctuationRestorer.alignment(Array("甲乙丙丁"), Array("甲丙丁戊"))
        #expect(mapping == [0, nil, 1, 2])
    }

    @Test func onlyPunctuatesSparseText() {
        #expect(PunctuationRestorer.isSparse("我們下週再開會報名的名單我再確認"))
        #expect(!PunctuationRestorer.isSparse("我們下週再開會，報名的名單我再確認。"))
        #expect(!PunctuationRestorer.isSparse("好的"))
    }

    @Test func splitsLongTextAtSentenceEnds() {
        let sentence = String(repeating: "我們今天討論預算", count: 6) + "。"
        let characters = Array(String(repeating: sentence, count: 5))
        let pieces = PunctuationRestorer.pieces(of: characters, lexicon: lexicon)
        #expect(pieces.count > 1)
        #expect(pieces.allSatisfy { $0.count <= PunctuationRestorer.maximumPieceLength })
        #expect(pieces.dropLast().allSatisfy { characters[$0.upperBound - 1] == "。" })
        #expect(pieces.first?.lowerBound == 0 && pieces.last?.upperBound == characters.count)
    }

    /// 假模型：在固定字後面加逗號；改字的版本用來確認檢查會擋下。
    struct CommaAfter: PunctuationAdder {
        let character: Character
        var rewrite = false
        func addPunctuation(to text: String) async throws -> String? {
            let output = text.replacingOccurrences(of: String(character), with: String(character) + "，")
            return rewrite ? output.replacingOccurrences(of: "週", with: "周") : output
        }
    }

    @Test func restoresPunctuationOrKeepsOriginal() async throws {
        let text = "我們下週再開會報名的名單我再確認"
        #expect(try await PunctuationRestorer.restore(in: text, lexicon: lexicon, adder: CommaAfter(character: "會"))
            == "我們下週再開會，報名的名單我再確認")
        // 模型順手改了字：字照原文，相同片段裡的標點照收。
        #expect(try await PunctuationRestorer.restore(in: text, lexicon: lexicon, adder: CommaAfter(character: "會", rewrite: true))
            == "我們下週再開會，報名的名單我再確認")
        #expect(try await PunctuationRestorer.restore(in: text, lexicon: lexicon, adder: Refusal()) == text)
    }

    struct Refusal: PunctuationAdder {
        func addPunctuation(to text: String) async throws -> String? { "抱歉，我無法處理這個請求。" }
    }

    @Test func selectionPolishAddsPunctuationAndRemovesFillers() async throws {
        let transcript = Transcript(
            sourceFileName: "a.m4a", engine: .fast, language: .zhTW, detectedLanguage: "zh-TW",
            audioDuration: 6, processingSeconds: 0, speakerDetection: true,
            segments: [
                TranscriptSegment(start: 0, end: 1, text: "嗯", speaker: "講者 1"),
                TranscriptSegment(start: 1, end: 3, text: "我們下週再開會報名的名單我我我再確認", speaker: "講者 1"),
                TranscriptSegment(start: 3, end: 4, text: "呃", speaker: "講者 2"),
            ])
        let paragraphs = try await Polisher.polishBySelection(
            transcript, lexicon: lexicon, chooser: ChineseHomophoneTests.AlwaysFirst(),
            punctuator: CommaAfter(character: "會")) { _ in }
        #expect(paragraphs.count == 2)
        #expect(paragraphs[0].original == "嗯我們下週再開會報名的名單我我我再確認")
        #expect(paragraphs[0].polished == "我們下週再開會，報名的名單我再確認")
        // 整段只有口頭禪：潤飾後是空的，匯出時不印。
        #expect(paragraphs[1].polished == "")
        var exported = transcript
        exported.polished = paragraphs
        #expect(!Exporter.polishedText(exported).contains("講者 2"))
    }

    @Test func selectionPolishKeepsAnswersToQuestions() async throws {
        let transcript = Transcript(
            sourceFileName: "a.m4a", engine: .fast, language: .zhTW, detectedLanguage: "zh-TW",
            audioDuration: 6, processingSeconds: 0, speakerDetection: true,
            segments: [
                TranscriptSegment(start: 0, end: 2, text: "名單你看過了嗎？", speaker: "講者 1"),
                TranscriptSegment(start: 2, end: 3, text: "嗯", speaker: "講者 2"),
                TranscriptSegment(start: 3, end: 4, text: "嗯，那就這樣。", speaker: "講者 1"),
            ])
        let paragraphs = try await Polisher.polishBySelection(
            transcript, lexicon: lexicon, chooser: ChineseHomophoneTests.AlwaysFirst()) { _ in }
        #expect(paragraphs.map(\.polished) == ["名單你看過了嗎？", "嗯", "那就這樣。"])
    }
}

@Suite struct UpdateCheckerTests {
    @Test func parsesAndComparesSemanticVersions() {
        #expect(SemanticVersion("v0.1.2") == SemanticVersion(major: 0, minor: 1, patch: 2))
        #expect(SemanticVersion("V1.2") == SemanticVersion(major: 1, minor: 2, patch: 0))
        #expect(SemanticVersion("v0.2.0-beta.1+42") == SemanticVersion(major: 0, minor: 2, patch: 0))
        #expect(SemanticVersion("  0.10.1 ") == SemanticVersion(major: 0, minor: 10, patch: 1))
        #expect(SemanticVersion("") == nil)
        #expect(SemanticVersion("1") == nil)
        #expect(SemanticVersion("v1.2.3.4") == nil)
        #expect(SemanticVersion("v1.a.0") == nil)

        // 數值比較：0.1.10 > 0.1.2（避免字典序誤判）。
        #expect(SemanticVersion("0.1.10")! > SemanticVersion("0.1.2")!)
        #expect(SemanticVersion("0.2.0")! > SemanticVersion("0.1.99")!)
        #expect(SemanticVersion("1.0.0")! > SemanticVersion("0.99.99")!)
    }

    @Test func parsesGitHubReleaseAndZipAsset() throws {
        let json = """
        {
          "tag_name": "v0.2.0",
          "name": "Lisvo 0.2.0",
          "body": "新增遠端更新檢查。",
          "html_url": "https://github.com/Archcross/lisvo/releases/tag/v0.2.0",
          "published_at": "2026-12-13T01:00:00Z",
          "assets": [
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://github.com/Archcross/lisvo/releases/download/v0.2.0/SHA256SUMS.txt"
            },
            {
              "name": "Lisvo-0.2.0.zip",
              "browser_download_url": "https://github.com/Archcross/lisvo/releases/download/v0.2.0/Lisvo-0.2.0.zip"
            }
          ]
        }
        """
        let info = try UpdateChecker.parseRelease(from: Data(json.utf8))
        #expect(info.version == SemanticVersion(major: 0, minor: 2, patch: 0))
        #expect(info.tagName == "v0.2.0")
        #expect(info.name == "Lisvo 0.2.0")
        #expect(info.notes == "新增遠端更新檢查。")
        #expect(info.releaseURL.absoluteString == "https://github.com/Archcross/lisvo/releases/tag/v0.2.0")
        #expect(info.downloadURL?.absoluteString == "https://github.com/Archcross/lisvo/releases/download/v0.2.0/Lisvo-0.2.0.zip")
        #expect(info.publishedAt != nil)
    }

    @Test func parseReleaseAllowsMissingZipAsset() throws {
        let json = """
        {
          "tag_name": "v0.1.3",
          "html_url": "https://github.com/Archcross/lisvo/releases/tag/v0.1.3",
          "assets": []
        }
        """
        let info = try UpdateChecker.parseRelease(from: Data(json.utf8))
        #expect(info.name == "v0.1.3")
        #expect(info.notes.isEmpty)
        #expect(info.downloadURL == nil)
    }

    @Test func checkReturnsUpdateAvailableAndUpToDate() async throws {
        let json = """
        {
          "tag_name": "v0.2.0",
          "name": "0.2.0",
          "body": "修正問題",
          "html_url": "https://github.com/Archcross/lisvo/releases/tag/v0.2.0"
        }
        """
        let checker = makeStubChecker(statusCode: 200, body: json)

        let available = try await checker.check(currentVersion: "0.1.2")
        guard case .updateAvailable(let current, let release) = available else {
            Issue.record("預期應回傳 updateAvailable")
            return
        }
        #expect(current == SemanticVersion(major: 0, minor: 1, patch: 2))
        #expect(release.version == SemanticVersion(major: 0, minor: 2, patch: 0))

        let upToDate = try await checker.check(currentVersion: "0.2.0")
        #expect(upToDate == .upToDate(
            current: SemanticVersion(major: 0, minor: 2, patch: 0),
            latest: SemanticVersion(major: 0, minor: 2, patch: 0)
        ))
    }

    @Test func checkMapsHTTPErrorsAndInvalidJSON() async {
        let rateLimited = makeStubChecker(statusCode: 403, body: "{}")
        await #expect(throws: UpdateCheckError.rateLimited) {
            try await rateLimited.check(currentVersion: "0.1.2")
        }

        let notFound = makeStubChecker(statusCode: 404, body: "{}")
        await #expect(throws: UpdateCheckError.notFound) {
            try await notFound.check(currentVersion: "0.1.2")
        }

        let malformed = makeStubChecker(statusCode: 200, body: "not-json")
        await #expect(throws: UpdateCheckError.invalidReleaseData) {
            try await malformed.check(currentVersion: "0.1.2")
        }
    }

    private func makeStubChecker(statusCode: Int, body: String) -> UpdateChecker {
        let url = UpdateChecker.defaultLatestReleaseAPI
        return UpdateChecker(endpoint: url) { request in
            let response = HTTPURLResponse(url: request.url ?? url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), response)
        }
    }
}

@Suite struct ReleaseNotesTests {
    private func plain(_ markdown: String) -> [String] {
        ReleaseNotes.lines(from: markdown).map { String($0.text.characters) }
    }

    @Test func showsOnlyChangesWithoutMarkdownMarks() {
        let markdown = """
            ## 這一版的變更

            - **設定更精簡**。放在同一列。
            - 名稱例如 `2026-12-23 1405-主旨`。

            請看 [0.1.3 的說明](https://example.com/a)。

            ## 安裝或更新

            ```bash
            curl example
            ```

            SHA-256：`abc`
            """
        let lines = ReleaseNotes.lines(from: markdown)
        #expect(lines.map(\.kind) == [.heading, .bullet, .bullet, .text])
        #expect(plain(markdown) == ["這一版的變更", "設定更精簡。放在同一列。", "名稱例如 2026-12-23 1405-主旨。", "請看 0.1.3 的說明。"])
        #expect(lines[3].text.runs.contains { $0.link?.absoluteString == "https://example.com/a" })
    }

    @Test func removesBoldMarksNextToChinesePunctuation() {
        #expect(plain("- 改成**「主旨」**在後") == ["改成「主旨」在後"])
        #expect(plain("> **安裝檔已移除。**") == ["安裝檔已移除。"])
        #expect(plain("修正問題\r\n新增功能") == ["修正問題", "新增功能"])
        #expect(plain("").isEmpty)
    }
}
