import AppKit
import Foundation
import Observation
import TranscriberCore
import UniformTypeIdentifiers

/// 講者人數選單：0 = 不分講者，-1 = 自動判斷，其餘為指定人數。
enum SpeakerChoice {
    static let off = 0
    static let auto = -1
    static let options: [Int] = [auto, 2, 3, 4, 5, 6, off]

    static func label(_ value: Int) -> String {
        switch value {
        case off: "不分講者"
        case auto: "自動判斷人數"
        default: "\(value) 位講者"
        }
    }
}

/// Lisvo 做的兩件事，同一時間只能進行一件。
enum WorkTask: String, CaseIterable, Identifiable {
    case transcribe, live

    var id: Self { self }
    var label: String { self == .transcribe ? "轉錄" : "字幕" }
    var help: String { self == .transcribe ? "把音檔或影片轉成逐字稿" : "把電腦聲音或麥克風即時顯示成字幕" }
}

/// 主視窗的狀態與檔案轉錄流程。同一份畫面狀態分在幾個檔案處理：
/// - AppModel+Transcript.swift：修改逐字稿、講者改名與辨認
/// - AppModel+Live.swift：即時字幕與草稿
/// 獨立的功能各有自己的類別：LiveTranslationModel、InboxModel、UpdateModel。
/// 分檔後這裡的狀態不能標 private(set)，但只有 AppModel 自己的檔案可以改，畫面只讀。
@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable {
        case idle
        case running
        case finished(URL)
        case failed(String)
        case cancelled
    }

    var inputURL: URL?
    var outputDirectory: URL {
        didSet { UserDefaults.standard.set(outputDirectory.path, forKey: Keys.output) }
    }
    var mode: EngineKind {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: Keys.mode)
            // 台灣版僅支援中文，Apple 需要指定語言。
            if !mode.languages.contains(language) { language = .zhTW }
        }
    }
    var language: TranscriptionLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: Keys.language) }
    }
    let hasOverlapModel = Bundle.main.url(forResource: "MossFormer2", withExtension: "npz") != nil
    var separateOverlap = false
    var speakerChoice: Int {
        didSet { UserDefaults.standard.set(speakerChoice, forKey: Keys.speakers) }
    }
    var polish: Bool {
        didSet { UserDefaults.standard.set(polish, forKey: Keys.polish) }
    }
    /// 精確模式的常用詞原文，只存在這台 Mac 的偏好設定。
    var vocabularyText: String {
        didSet { UserDefaults.standard.set(vocabularyText, forKey: Keys.vocabulary) }
    }
    /// 即時字幕要聽的語言（影片或會議裡說的話）。和檔案轉錄的語言分開記：
    /// Apple 即時辨識不能自動偵測語言，共用同一個選單時，看英文影片很容易忘了切換，結果用中文模型聽英文。
    var liveSource: TranscriptionLanguage {
        didSet {
            UserDefaults.standard.set(liveSource.rawValue, forKey: Keys.liveSource)
            // 換了要聽的語言後，原本的翻譯選項可能不能用（變成同一種語言、或中英互譯但不是聽中文），那就改回不翻譯。
            if !liveTranslation.isAvailable(listening: liveSource) { liveTranslation = .off }
        }
    }
    /// 即時字幕要聽電腦正在播放的聲音，還是麥克風。
    var liveAudio: LiveAudioSource {
        didSet { UserDefaults.standard.set(liveAudio.rawValue, forKey: Keys.liveAudio) }
    }
    /// 即時字幕要翻成哪種語言。
    var liveTranslation: TranslationTarget {
        didSet { UserDefaults.standard.set(liveTranslation.rawValue, forKey: Keys.liveTranslation) }
    }

    /// 即時字幕可以聽的語言：Apple 即時辨識一定要指定，所以沒有「自動偵測」。
    static let liveSourceOptions = TranscriptionLanguage.allCases.filter { $0 != .auto }
    /// 翻譯選單不列出和「聽」同一種的語言，避免中文翻中文；中英互譯只在聽中文（台灣）時列出。
    var liveTranslationOptions: [TranslationTarget] {
        TranslationTarget.allCases.filter { $0.isAvailable(listening: liveSource) }
    }

    var phase: Phase = .idle
    var stageText = ""
    var progress: Double?
    var sideStageText = ""
    var notices: [String] = []
    /// 目前要顯示的句子。轉錄中是即時結果，完成後換成已對好講者的最終結果。
    var segments: [TranscriptSegment] = []
    var isFinalized = false
    /// 原始音檔的播放器。點逐字稿的某句就只播那一句。
    let playback = AudioPlayback()
    /// 最後點的那一句，用來標亮。
    var playingSegmentID: UUID?

    private var job: Task<Void, Never>?

    /// 剛轉好的逐字稿，講者改名後用來更新已匯出的檔案。
    var finishedResult: PipelineResult?
    var speakerSaveIssue: String?
    /// 正在修改的那一句。草稿放在這裡，捲動畫面時不會消失。
    var correction: SegmentDraft?
    /// 剛改完、等使用者決定要不要加入詞庫的詞。
    var termSuggestion: TermSuggestion?
    /// 詞庫建議的輸入框正在打字。只是顯示建議時，空白鍵仍可播放。
    var isTypingTerm = false
    let vault = VoiceVault()
    var vaultIsEmpty = true
    var isIdentifying = false
    /// 講者 → 可能是誰。不夠確定，等使用者確認。
    var speakerSuggestions: [String: String] = [:]
    var isShowingVoices = false

    /// 目前顯示的音檔是不是從手機來的；是的話逐字稿存到 iCloud，輸出列也顯示 iCloud 的位置。
    var inputFromInbox = false
    /// iPhone 收件（iCloud）。
    let inbox: InboxModel
    /// 檢查新版。
    let updates: UpdateModel
    /// 字幕的即時翻譯。
    let translation = LiveTranslationModel()

    /// 即時字幕進行中（從按下開始到最後一句定案、存檔完成）。
    var isLive = false
    /// 正在準備（確認語言包、取得錄音權限），這段時間按鈕不能再按。
    var isStartingLive = false
    /// 正在說、還會被修正的文字。
    var liveVolatile = ""
    var liveTranscriber: LiveTranscriber?
    var liveCapture: (any LiveAudioCapture)?
    /// 這次字幕實際用的聲音來源；存檔時寫進逐字稿。
    var liveAudioInUse: LiveAudioSource = .system
    var liveEvents: AsyncStream<LiveEvent>.Continuation?
    var liveConsumer: Task<Void, Never>?
    var liveStartedAt: Date?
    /// 這場字幕的草稿，邊說邊寫；逐字稿存好才刪。
    var liveDraft: LiveDraft?
    /// 字幕已停止，正在命名與存檔。
    var isSavingLive = false
    /// 檔案轉錄的原稿已經存檔，正在潤飾或命名。
    private(set) var isOriginalSaved = false
    var liveLanguage: TranscriptionLanguage = .zhTW
    let subtitleWindow = SubtitleWindowController()

    var isRunning: Bool { phase == .running }

    /// 主視窗上方要顯示哪一組設定。進行中固定顯示正在做的那一組，停止鈕才不會被切走。
    var task: WorkTask {
        if isLive { return .live }
        return isRunning ? .transcribe : chosenTask
    }

    /// 使用者選的那一組，下次打開沿用。
    var chosenTask = WorkTask(rawValue: UserDefaults.standard.string(forKey: Keys.task) ?? "") ?? .transcribe {
        didSet { UserDefaults.standard.set(chosenTask.rawValue, forKey: Keys.task) }
    }

    var languageOptions: [TranscriptionLanguage] {
        mode.languages
    }

    var canStart: Bool { inputURL != nil && !isRunning && !isLive }

    private enum Keys {
        static let task = "task"
        static let output = "outputDirectory"
        static let mode = "mode"
        static let language = "language"
        static let speakers = "speakerChoice"
        static let polish = "polish"
        static let vocabulary = "vocabulary"
        static let liveTranslation = "liveTranslation"
        static let liveSource = "liveSource"
        static let liveAudio = "liveAudio"
    }

    init() {
        let defaults = UserDefaults.standard
        if let path = defaults.string(forKey: Keys.output) {
            outputDirectory = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            outputDirectory = Self.defaultOutputDirectory
        }
        // 測試版獨立保存偏好，不和正式版搶收 iCloud 及上次未完成的即時字幕。
        let preview = Bundle.main.bundleIdentifier?.hasPrefix("com.archcross.transcriber.preview") == true
        mode = EngineKind.restoredMode(defaults.string(forKey: Keys.mode), fallback: preview ? .precise : .fast)
        language = defaults.string(forKey: Keys.language).flatMap(TranscriptionLanguage.init(rawValue:)) ?? .zhTW
        speakerChoice = defaults.object(forKey: Keys.speakers) as? Int ?? SpeakerChoice.auto
        polish = defaults.bool(forKey: Keys.polish)
        vocabularyText = defaults.string(forKey: Keys.vocabulary) ?? ""
        var source = defaults.string(forKey: Keys.liveSource).flatMap(TranscriptionLanguage.init(rawValue:)) ?? .zhTW
        if source == .auto { source = .zhTW }
        let savedTranslation = defaults.string(forKey: Keys.liveTranslation).flatMap(TranslationTarget.init(rawValue:)) ?? .off
        liveSource = source
        liveAudio = defaults.string(forKey: Keys.liveAudio).flatMap(LiveAudioSource.init(rawValue:)) ?? .system
        liveTranslation = savedTranslation.isAvailable(listening: source) ? savedTranslation : .off
        updates = UpdateModel(automaticByDefault: !preview)
        inbox = InboxModel(isEnabled: !preview)
        vaultIsEmpty = vault.isEmpty
        if !mode.languages.contains(language) { language = .zhTW }
        if !preview { Task { await recoverDrafts() } }
        translation.app = self
        inbox.startWatching(for: self)
    }

    // MARK: - 選檔

    func setInput(_ url: URL) {
        setInput(url, fromInbox: false)
        if inputURL == url { chosenTask = .transcribe }
    }

    func setInput(_ url: URL, fromInbox: Bool) {
        guard !isRunning, !isLive else { return }
        inputURL = url
        inputFromInbox = fromInbox
        playback.load(url)
        resetResult()
    }

    /// 清掉畫面上的音檔與逐字稿，回到剛打開的樣子。已存的逐字稿和原始音檔都不動。
    func clearInput() {
        guard !isRunning, !isLive, !isSavingLive else { return }
        inputURL = nil
        inputFromInbox = false
        playback.unload()
        resetResult()
    }

    private func resetResult() {
        playingSegmentID = nil
        clearSpeakers()
        phase = .idle
        segments = []
        isFinalized = false
        notices = []
        stageText = ""
        sideStageText = ""
        progress = nil
    }

    /// 拖進來的檔案不是音檔或影片：告訴使用者，不要沒有反應。
    func reportUnsupportedInput() {
        guard !isRunning, !isLive else { return }
        notices = ["這個檔案不是支援的音檔或影片。"]
    }

    func chooseInput() {
        guard !isRunning, !isLive else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = SupportedMedia.types
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "選擇要轉錄的音檔或影片"
        if panel.runModal() == .OK, let url = panel.url { setInput(url) }
    }

    func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = outputDirectory
        panel.prompt = "選擇"
        panel.message = "逐字稿會存在這個資料夾裡，每次轉錄一個子資料夾"
        if panel.runModal() == .OK, let url = panel.url { outputDirectory = url }
    }

    /// 這次轉錄的逐字稿會存到哪裡：手機來的放 iCloud，其他照使用者設定。
    var activeOutputDirectory: URL {
        if inputFromInbox, let folders = inbox.folders { return folders.transcripts }
        return outputDirectory
    }

    static let defaultOutputDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("逐字稿", isDirectory: true)

    /// 設定視窗顯示用的路徑。
    var outputDisplayPath: String { (outputDirectory.path as NSString).abbreviatingWithTildeInPath }

    /// 輸出位置現在能不能寫入。主畫面看不到輸出位置，開始前先檢查，免得轉完才發現存不進去（例如外接硬碟沒接）。
    func canSave(to directory: URL) -> Bool {
        let manager = FileManager.default
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        if manager.isWritableFile(atPath: directory.path) { return true }
        let path = (directory.path as NSString).abbreviatingWithTildeInPath
        phase = .failed("不能存到「\(path)」，請到「聽字 > 設定」換位置")
        return false
    }

    func revealOutputDirectory() {
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(outputDirectory)
    }

    /// 剛完成的逐字稿資料夾；還沒完成時是 nil。
    var resultFolder: URL? {
        guard case .finished(let folder) = phase else { return nil }
        return folder
    }

    func openResult() {
        guard let resultFolder else { return }
        if !NSWorkspace.shared.open(resultFolder) { notices = ["找不到這份逐字稿，可能已經搬走或刪除。"] }
    }

    // MARK: - 播放

    /// 只播這一句：從句首播到句尾就停。
    func play(_ segment: TranscriptSegment) {
        playingSegmentID = segment.id
        playback.playClip(from: segment.start, to: segment.end)
    }

    /// 要標亮的那一句。
    /// - 點過某句：標那一句。不用播放時間反推，因為句尾的時間常常等於下一句的開頭，播完會誤標到下一句。
    /// - 沒點過、直接按空白鍵一路播：標開始時間不晚於目前播放位置的最後一句。
    ///   句子之間的空檔仍標著上一句，畫面才不會一閃一閃。
    var activeSegmentID: UUID? {
        guard playback.hasStarted, !segments.isEmpty else { return nil }
        // 轉錄完成時句子會整批換成最終結果，舊的 id 找不到，就改用播放時間推算。
        if playback.clip != nil, let id = playingSegmentID, segments.contains(where: { $0.id == id }) {
            return id
        }
        let time = playback.currentTime
        var low = 0
        var high = segments.count - 1
        var found: Int?
        // segments 已依開始時間排序，用二分搜尋。
        while low <= high {
            let mid = (low + high) / 2
            if segments[mid].start <= time {
                found = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return found.map { segments[$0].id }
    }

    // MARK: - 執行

    func start() {
        guard let inputURL, !isRunning, canSave(to: activeOutputDirectory) else { return }
        let settings = JobSettings(
            engine: mode,
            language: language,
            speakerDetection: speakerChoice != SpeakerChoice.off,
            speakerCount: speakerChoice > 0 ? speakerChoice : nil,
            polish: mode != .precise && polish,
            outputDirectory: activeOutputDirectory,
            separateOverlap: hasOverlapModel && separateOverlap,
            vocabulary: Vocabulary(vocabularyText)
        )

        phase = .running
        clearSpeakers()
        isOriginalSaved = false
        segments = []
        isFinalized = false
        playingSegmentID = nil
        notices = []
        stageText = "準備中"
        sideStageText = ""
        progress = nil

        // 流程在背景跑，事件依序排進這條串流，由主執行緒照順序更新畫面。
        let (events, continuation) = AsyncStream.makeStream(of: PipelineEvent.self, bufferingPolicy: .unbounded)
        let consumer = Task { @MainActor [weak self] in
            for await event in events { self?.handle(event) }
        }

        job = Task { [weak self] in
            let outcome: Phase
            var finished: PipelineResult?
            do {
                let result = try await TranscriptionPipeline.run(input: inputURL, settings: settings) { event in
                    continuation.yield(event)
                }
                outcome = .finished(result.outputFolder)
                finished = result
            } catch {
                outcome = (error is CancellationError || Task.isCancelled) ? .cancelled : .failed(error.localizedDescription)
            }
            // 先把已送出的事件處理完，再切換到結束狀態，避免最後的結果被丟掉。
            continuation.finish()
            await consumer.value
            self?.finish(outcome, result: finished)
        }
    }

    func stop() {
        job?.cancel()
        stageText = "停止中"
    }

    private func finish(_ newPhase: Phase, result: PipelineResult?) {
        phase = newPhase
        progress = nil
        sideStageText = ""
        switch newPhase {
        case .finished: stageText = "完成"
        case .cancelled: stageText = "已停止"
        case .failed: stageText = ""
        default: break
        }
        job = nil
        finishInboxFile()
        guard let result else { return }
        finishedResult = result
        guard result.transcript.speakerDetection else { return }
        // 手機傳來的檔案轉完時人可能不在電腦前，不主動跳驗證，留「辨認講者」按鈕。
        if canIdentify, !inputFromInbox { identifySpeakers() }
    }

    // MARK: - 結束 App

    /// 結束 App 會中斷的工作；沒有就可以直接結束。
    enum QuitBlocker {
        case live
        case transcribing(originalSaved: Bool)
    }

    var quitBlocker: QuitBlocker? {
        if isLive || isSavingLive { return .live }
        return isRunning ? .transcribing(originalSaved: isOriginalSaved) : nil
    }

    /// 手機來的音檔轉完後會搬到「已處理」，播放器改指到新位置，點句播放才能繼續用。
    private func finishInboxFile() {
        do {
            guard let moved = try inbox.finishCurrentFile(succeeded: resultFolder != nil) else { return }
            inputURL = moved
            playback.load(moved)
        } catch {
            notices.append("逐字稿已存好，但音檔無法移到「已處理」：\(error.localizedDescription)")
        }
    }

    private func handle(_ event: PipelineEvent) {
        guard isRunning else { return }
        switch event {
        case .stage(let track, let text):
            switch track {
            case .transcription:
                stageText = text
                progress = nil
            case .speakers:
                // 分講者和轉錄同時跑，分開顯示，避免兩邊的進度互相覆蓋。
                if segments.isEmpty, !isFinalized { stageText = text } else { sideStageText = text }
            }
        case .progress(let track, let value):
            if track == .transcription { progress = value }
        case .liveSegments(let newSegments):
            guard !isFinalized else { return }
            segments.append(contentsOf: newSegments)
            segments.sort { $0.start < $1.start }
        case .originalSaved(let transcript):
            // 潤飾要一段時間，先讓使用者看到對好講者的完整原稿。
            isOriginalSaved = true
            segments = transcript.segments
            isFinalized = true
        case .transcriptReady(let transcript):
            segments = transcript.segments
            isFinalized = true
        case .notice(let text):
            // 保險起見，同樣的提示只顯示一次。
            if !notices.contains(text) { notices.append(text) }
        }
    }
}
