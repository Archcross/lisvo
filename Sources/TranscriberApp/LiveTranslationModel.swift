import Foundation
import Observation
import TranscriberCore
import Translation

/// 即時字幕的翻譯：語言包、排隊翻譯、字幕視窗的譯文。
@MainActor
@Observable
final class LiveTranslationModel {
    /// 這次字幕有沒有開翻譯；決定字幕視窗要不要顯示譯文那一行。
    private(set) var isActive = false
    /// 字幕視窗的譯文：最近幾句定案的譯文，接上正在說的這段已翻好的部分。
    private(set) var text = ""
    /// 翻譯的狀態訊息（例如下載語言包中），有的話字幕視窗的譯文區顯示它。
    private(set) var notice = ""
    /// 定案當下字幕上顯示的譯文。整句重翻好之前先顯示它，譯文才不會在定案那一刻消失。
    private var frozenTranslations: [UUID: String] = [:]
    /// 要下載的翻譯語言包。設定後主視窗會跳出系統的下載提示，下載完呼叫 downloadFinished。
    private(set) var downloadRequest: TranslationSession.Configuration?
    /// 下載語言包期間記住這次要準備的翻譯方向，下載完回來檢查下一個方向。
    private var pendingDirections: [TranslationTarget: Locale.Language]?
    /// 這次字幕翻成哪種語言。
    private(set) var target: TranslationTarget = .off
    private var listening: TranscriptionLanguage = .zhTW
    /// 字幕的句子、草稿與提示都在 AppModel。
    @ObservationIgnored weak var app: AppModel?
    /// 原文 → 譯文。同一段（暫定時看過、定案後又出現）只翻一次。
    private var cache: [String: String] = [:]
    private var requested: Set<String> = []
    private var queue: AsyncStream<Job>.Continuation?
    private var worker: Task<Void, Never>?
    /// 暫定文字最後還沒遇到標點的部分。
    private var liveUnfinished = ""
    /// 還沒遇到標點那部分的暫時譯文，和翻譯當時的原文。
    private var unfinishedTranslation: (source: String, text: String)?
    private var unfinishedInFlight = false
    private var unfinishedLastRequested: Date?

    /// 翻譯工作依序處理的項目。
    private enum Job {
        /// 遇到標點的一段，譯文存進快取。
        case piece(String)
        /// 翻「目前」還沒遇到標點的部分；執行時才讀最新的文字，排隊期間說了更多也不會翻到舊的。
        case unfinished
    }

    /// 決定這次字幕要不要翻譯：語言包已安裝就開始；還沒下載就請主視窗跳出下載提示，字幕先不翻。
    func prepare(target: TranslationTarget, listening: TranscriptionLanguage) async {
        reset()
        self.target = target
        self.listening = listening
        guard target != .off else { return }
        let directions = target.directions(listening: listening)
        guard !directions.isEmpty else {
            let error: LiveTranslatorError = target == .bilingual ? .bilingualNeedsChinese : .sameLanguage
            app?.notices.append(error.localizedDescription)
            return
        }
        isActive = true
        await startTranslation(directions)
    }

    /// 每個翻譯方向的語言包都裝好就開始翻。還沒下載的方向一次請主視窗跳一個下載提示，
    /// 下載完（downloadFinished）再回來檢查下一個；中英互譯有兩個方向。
    private func startTranslation(_ directions: [TranslationTarget: Locale.Language]) async {
        for (target, source) in directions.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            guard let language = target.language else { continue }
            let status = await LiveTranslator.status(from: source, to: language)
            // 查詢期間字幕可能已經停止。
            guard app?.isLive == true, isActive else { return }
            switch status {
            case .installed:
                continue
            case .supported:
                pendingDirections = directions
                notice = "下載翻譯語言包中…"
                downloadRequest = TranslationSession.Configuration(source: source, target: language)
                return
            case .unsupported:
                isActive = false
                app?.notices.append(LiveTranslatorError.unsupported.localizedDescription)
                return
            @unknown default:
                isActive = false
                return
            }
        }
        startWorker(directions)
        // 準備或下載期間已經定案的句子補翻，存檔時譯文才完整。暫定文字等下一次更新時自然會排進來。
        for segment in app?.segments ?? [] {
            requestTranslation(of: SentenceSplitter.allSentences(segment.text))
        }
    }

    /// 主視窗的下載提示結束後呼叫（下載完成或使用者取消都會呼叫）。
    func downloadFinished() async {
        guard let request = downloadRequest else { return }
        downloadRequest = nil
        let directions = pendingDirections
        pendingDirections = nil
        guard app?.isLive == true, isActive, let directions, let source = request.source, let target = request.target else { return }
        notice = ""
        guard await LiveTranslator.status(from: source, to: target) == .installed else {
            isActive = false
            app?.notices.append("沒有下載翻譯語言包，這次字幕不翻譯。")
            return
        }
        await startTranslation(directions)
    }

    /// 一條工作依序翻譯排進來的項目，翻好就更新字幕的譯文。每段依原文決定方向（中英互譯時中文翻英文、英文翻中文）。
    /// 只用一條：TranslationSession 不能同時翻兩段（見 LiveTranslator）。
    private func startWorker(_ directions: [TranslationTarget: Locale.Language]) {
        var translators: [TranslationTarget: LiveTranslator] = [:]
        for (target, source) in directions {
            guard let language = target.language else { continue }
            translators[target] = LiveTranslator(source: source, target: language)
        }
        let mode = target
        let (stream, continuation) = AsyncStream.makeStream(of: Job.self, bufferingPolicy: .unbounded)
        queue = continuation
        worker = Task { @MainActor [weak self] in
            for await job in stream {
                switch job {
                case .piece(let text):
                    // 翻譯失敗的段落記成空字串，不重試，避免卡住後面的段落。
                    let translated = (try? await translators[mode.resolved(for: text)]?.translate(text)) ?? ""
                    guard let self else { return }
                    self.cache[text] = translated
                    self.app?.writeDraft { try $0.appendTranslation(of: text, translated) }
                case .unfinished:
                    guard let source = self?.liveUnfinished, !source.isEmpty else {
                        self?.unfinishedInFlight = false
                        continue
                    }
                    let translated = (try? await translators[mode.resolved(for: source)]?.translate(source)) ?? ""
                    guard let self else { return }
                    self.unfinishedInFlight = false
                    // 翻譯期間這段已經遇到標點或定案，就不用這個暫時譯文了。
                    if !translated.isEmpty, self.liveUnfinished.hasPrefix(source) {
                        self.unfinishedTranslation = (source, translated)
                    }
                }
                self?.refreshText()
            }
        }
    }

    // MARK: - 字幕更新時呼叫

    func volatileChanged(to text: String) {
        // 暫定文字遇到逗號或句號的段落就先翻，不等定案（定案約 15 秒一次，等它譯文會落後太多）。
        let (pieces, remainder) = SentenceSplitter.split(text, at: .clause)
        requestTranslation(of: pieces)
        liveUnfinished = remainder
        requestUnfinishedTranslation()
        refreshText()
    }

    /// 句子加進逐字稿之前呼叫：這時 liveVolatile 還是這句定案前的暫定文字，記下字幕上正顯示的譯文。
    func willFinalize(_ segment: TranscriptSegment) {
        frozenTranslations[segment.id] = currentTranslation()
    }

    /// 句子加進逐字稿之後呼叫。
    func didFinalize(_ segment: TranscriptSegment) {
        let kept = Set((app?.segments ?? []).suffix(AppModel.subtitleHistory).map(\.id))
        frozenTranslations = frozenTranslations.filter { kept.contains($0.key) }
        liveUnfinished = ""
        unfinishedTranslation = nil
        // 定案後按整句重翻一次：前後文完整、翻得比較準，存檔的譯文用這個。
        requestTranslation(of: SentenceSplitter.allSentences(segment.text))
        refreshText()
    }

    /// 等排隊中的段落翻完，回傳全部譯文；這次沒有翻譯時是 nil。
    func finish() async -> [String: String]? {
        queue?.finish()
        await worker?.value
        return worker != nil ? cache : nil
    }

    // MARK: - 排隊與顯示

    private func requestTranslation(of pieces: [String]) {
        guard let queue else { return }
        for piece in pieces where !requested.contains(piece) {
            requested.insert(piece)
            queue.yield(.piece(piece))
        }
    }

    /// 還沒遇到標點的部分夠長時，暫時翻一次。同一時間只排一個，而且至少隔 1 秒，譯文才不會一直跳。
    private func requestUnfinishedTranslation() {
        guard let queue, !unfinishedInFlight,
              UnfinishedTranslationPolicy.isLongEnough(liveUnfinished, language: lengthLanguage(of: liveUnfinished)),
              unfinishedTranslation?.source != liveUnfinished
        else { return }
        let now = Date()
        if let last = unfinishedLastRequested, now.timeIntervalSince(last) < UnfinishedTranslationPolicy.minimumInterval { return }
        unfinishedLastRequested = now
        unfinishedInFlight = true
        queue.yield(.unfinished)
    }

    /// 算「夠不夠長」用哪種語言的規則：中英互譯時看這段本身是中文還是英文。
    private func lengthLanguage(of text: String) -> TranscriptionLanguage {
        guard target == .bilingual else { return listening }
        return BilingualText.isChinese(text) ? .zhTW : .en
    }

    /// 字幕視窗的譯文：最近幾句定案的譯文，接上正在說的這段。和原文一樣從底部往上滾，不省略。
    private func refreshText() {
        guard queue != nil else { return }
        var blocks = (app?.segments ?? []).suffix(AppModel.subtitleHistory).map(displayedTranslation(of:))
        blocks.append(currentTranslation())
        text = target.join(blocks)
    }

    /// 定案的句子：整句重翻好就用整句的譯文（比較準），還沒好就用定案當下字幕上的譯文。
    private func displayedTranslation(of segment: TranscriptSegment) -> String {
        if let whole = LiveTranslationExport.translation(of: segment, cache: cache, target: target),
           !whole.isEmpty {
            return whole
        }
        return frozenTranslations[segment.id] ?? ""
    }

    /// 正在說的這段：遇到標點的段落已翻好的譯文，加上還沒遇到標點那部分的暫時譯文。
    private func currentTranslation() -> String {
        guard let volatile = app?.liveVolatile, !volatile.isEmpty else { return "" }
        var parts = SentenceSplitter.split(volatile, at: .clause).complete
            .compactMap { cache[$0] }
            .filter { !$0.isEmpty }
        // 辨識器改寫了前面的字時，原文對不上，暫時譯文先不顯示，等下一次重翻。
        if let unfinished = unfinishedTranslation, liveUnfinished.hasPrefix(unfinished.source) {
            parts.append(unfinished.text)
        }
        return target.join(parts)
    }

    func reset() {
        queue?.finish()
        worker?.cancel()
        queue = nil
        worker = nil
        cache = [:]
        requested = []
        liveUnfinished = ""
        unfinishedTranslation = nil
        unfinishedInFlight = false
        unfinishedLastRequested = nil
        downloadRequest = nil
        pendingDirections = nil
        text = ""
        notice = ""
        frozenTranslations = [:]
        isActive = false
    }
}
