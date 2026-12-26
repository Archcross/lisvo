import AppKit
import SwiftUI
import TranscriberCore
import Translation
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var isDropTargeted = false

    var body: some View {
        @Bindable var model = model
        // 和 Safari 一樣：控制項是浮在上面的玻璃，逐字稿鋪滿整個視窗，從玻璃下面捲過去。
        transcript
            .safeAreaBar(edge: .top, spacing: 0) { floatingRows }
            .safeAreaBar(edge: .bottom, spacing: 0) { statusBar }
            .toolbar { toolbarContent }
            .toolbar(removing: .title)
        // 工具列要放得下全部項目，再窄系統會把開始按鈕收進「>>」。
        .frame(minWidth: 760, minHeight: 560)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: SupportedMedia.isSupported) else {
                model.reportUnsupportedInput()
                return false
            }
            model.setInput(url)
            return true
        } isTargeted: { isDropTargeted = $0 }
        // 即時翻譯的語言包還沒下載時，由這裡跳出系統的下載提示。
        .translationTask(model.translationDownloadRequest) { session in
            await LiveTranslator.prepareDownload(LiveTranslator.SessionBox(session))
            await model.translationDownloadFinished()
        }
        .sheet(isPresented: $model.isShowingVoices) { VoicesSheet() }
        .sheet(item: $model.updateDialog) { state in
            UpdateDialogView(
                state: state,
                onOpenRelease: { model.openReleasePage($0) },
                onSkip: { model.skipUpdate($0) },
                onClose: { model.updateDialog = nil }
            )
        }
    }

    // MARK: - 上方：工具列

    /// 用系統工具列，玻璃外觀由 macOS 畫，不自己加底色。
    /// 一個功能一顆按鈕：中間用 ToolbarSpacer 隔開，否則系統會把相鄰的併成一條。
    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) { taskSwitch }
        ToolbarSpacer(.fixed, placement: .navigation)
        switch model.task {
        case .transcribe: transcribeControls
        case .live: liveControls
        }
        ToolbarSpacer(.flexible)
        ToolbarItem(placement: .primaryAction) { actionButton }
    }

    /// 轉錄／字幕切換。進行中鎖住，避免切走後找不到停止鈕。
    private var taskSwitch: some View {
        let isLocked = isBusy
        return Picker("工作", selection: Binding(get: { model.task }, set: { model.chosenTask = $0 })) {
            ForEach(WorkTask.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(isLocked)
        .help(isLocked ? "先停止目前的工作才能切換" : model.task.help)
    }

    /// 有內容才出現的玻璃條：更新橫幅（有新版時）、音檔與講者（同一行）。
    @ViewBuilder
    private var floatingRows: some View {
        let hasInfoRow = (model.task == .transcribe && model.inputURL != nil) || model.resultFolder != nil || !model.speakers.isEmpty
        if model.availableUpdate != nil || hasInfoRow {
            GlassEffectContainer(spacing: 0) {
                VStack(spacing: RowMetrics.gap) {
                    if let release = model.availableUpdate {
                        UpdateBannerRow(
                            release: release,
                            onShowDetails: model.showAvailableUpdateDetails,
                            onDownload: { model.openReleasePage(release.releaseURL) },
                            onDismiss: model.dismissUpdateBanner
                        )
                    }
                    if hasInfoRow { infoRow }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    /// 同一行：左邊是音檔（點一下換檔、按叉號清除）和講者（點一下改名），右邊是圖示按鈕，完成後才有打開逐字稿。
    /// 還沒選檔案時不顯示，選檔在中間的空白處。輸出位置在「設定」裡改。
    private var infoRow: some View {
        HStack(spacing: RowMetrics.gap) {
            if model.task == .transcribe, let input = model.inputURL {
                Button(action: model.chooseInput) {
                    infoLabel(input.lastPathComponent, symbol: model.inputFromInbox ? "iphone" : "waveform")
                }
                .help("\(input.lastPathComponent)（點一下換檔案）")
                .disabled(model.isRunning)
            } else if let folder = model.resultFolder {
                // 即時字幕沒有音檔，存好後顯示逐字稿的名稱。
                Button(action: model.openResult) {
                    infoLabel(folder.lastPathComponent, symbol: "checkmark.circle")
                }
                .help("打開逐字稿資料夾")
            }
            InfoIconButton(title: "清除", symbol: "xmark", help: "清除，重新開始（已存的逐字稿和音檔不會刪除）", action: model.clearInput)
                .disabled(model.isRunning || model.isSavingLive)
            if model.speakers.isEmpty {
                Spacer(minLength: 0)
            } else {
                SpeakerChips()
                SpeakerActions()
            }
            if model.resultFolder != nil {
                InfoIconButton(title: "打開逐字稿資料夾", symbol: "folder", action: model.openResult)
            }
        }
        .buttonStyle(.glass)
        .controlSize(.large)
    }

    /// 名稱太長時從中間省略，留位置給講者。
    private func infoLabel(_ name: String, symbol: String) -> some View {
        Label(name, systemImage: symbol)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: 220)
            .fixedSize(horizontal: name.count < 16, vertical: true)
            .frame(height: RowMetrics.contentHeight)
    }

    private var isBusy: Bool { model.isRunning || model.isLive }

    /// 檔案轉錄的設定。選單內容本身看得出意思（「中文（台灣）」「自動判斷人數」），不另加欄位名稱。
    @ToolbarContentBuilder
    private var transcribeControls: some ToolbarContent {
        @Bindable var model = model
        ToolbarItem(placement: .navigation) {
            Picker("模式", selection: $model.mode) {
                ForEach(EngineKind.allCases) { Text($0.displayName).tag($0) }
            }
            .toolbarMenu(isDisabled: isBusy)
            .help("快速使用 Apple，標準使用 Qwen 台灣版。精確以 Qwen 為底，搭配 Apple 語音和 Apple Intelligence 核對用詞。")
        }
        ToolbarSpacer(.fixed, placement: .navigation)
        ToolbarItem(placement: .navigation) {
            Picker("語言", selection: $model.language) {
                ForEach(model.languageOptions) { Text($0.displayName).tag($0) }
            }
            .toolbarMenu(isDisabled: isBusy)
            .help("標準與精確支援中文（台灣）。其他語言請選快速。")
        }
        ToolbarSpacer(.fixed, placement: .navigation)
        ToolbarItem(placement: .navigation) {
            Picker("講者", selection: $model.speakerChoice) {
                ForEach(SpeakerChoice.options, id: \.self) { Text(SpeakerChoice.label($0)).tag($0) }
            }
            .toolbarMenu(isDisabled: isBusy)
            .help("音檔裡有幾個人說話")
        }
        ToolbarSpacer(.fixed, placement: .navigation)
        if model.mode != .precise {
            ToolbarItem(placement: .navigation) {
                Toggle("AI 潤飾", isOn: $model.polish)
                    .toggleStyle(.button)
                    .disabled(isBusy)
                    .help("用 Mac 內建 AI 修錯字、補標點、刪口頭禪。另存一份，原文不變。")
            }
        }
    }

    /// 即時字幕的設定：聽哪裡的聲音、什麼語言、要不要翻譯。
    /// 兩個語言選單看不出哪個是哪個，前面加「聽」「譯成」。
    @ToolbarContentBuilder
    private var liveControls: some ToolbarContent {
        @Bindable var model = model
        ToolbarItem(placement: .navigation) {
            Picker("來源", selection: $model.liveAudio) {
                ForEach(LiveAudioSource.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
            }
            .toolbarMenu(isDisabled: isBusy)
            .help("電腦聲音：網頁、影片、線上會議。麥克風：現場演講、面對面談話。")
        }
        ToolbarSpacer(.fixed, placement: .navigation)
        ToolbarItem(placement: .navigation) {
            Picker("聽", selection: $model.liveSource) {
                ForEach(AppModel.liveSourceOptions) { Text($0.displayName).tag($0) }
            }
            .toolbarMenu("聽", isDisabled: isBusy)
            .help("說話的語言。Mac 內建即時辨識不能自動偵測，要先選。")
        }
        ToolbarSpacer(.fixed, placement: .navigation)
        ToolbarItem(placement: .navigation) {
            Picker("譯成", selection: $model.liveTranslation) {
                ForEach(model.liveTranslationOptions) { Text($0.label).tag($0) }
            }
            .toolbarMenu("譯成", isDisabled: isBusy)
            .help("用 Mac 內建翻譯在本機翻譯；第一次用某組語言時會請你下載語言包。中英互譯（聽中文時才有）：同時聽中文和英文，中文翻成英文、英文翻成中文。")
        }
    }

    /// 開始或停止。停止鈕看的是正在做的事，不是目前選的分頁。
    @ViewBuilder
    private var actionButton: some View {
        if model.isRunning {
            Button(action: model.stop) { actionLabel("停止") }
                .keyboardShortcut(.cancelAction)
        } else if model.isLive {
            Button(action: model.toggleLive) { actionLabel("停止字幕") }
                .keyboardShortcut(.cancelAction)
                .disabled(model.isStartingLive)
        } else if model.task == .live {
            Button(action: model.toggleLive) { actionLabel("開始字幕") }
                .buttonStyle(.glassProminent)
                .help(model.liveAudio.help)
        } else {
            Button(action: model.start) { actionLabel("開始轉錄") }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canStart)
        }
    }

    /// 開始和停止同寬，切換時按鈕不會變大變小。
    private func actionLabel(_ title: String) -> some View {
        Text(title).frame(minWidth: 56)
    }

    // MARK: - 中間：逐字稿

    private var transcript: some View {
        @Bindable var model = model
        return TranscriptList(
            segments: model.segments,
            isFinal: model.isFinalized,
            // 即時字幕時也算「進行中」：顯示等待提示、新句子出現時自動捲到底。
            isRunning: model.isRunning || model.isLive,
            hasInput: model.inputURL != nil || model.isLive,
            task: model.task,
            mode: model.mode,
            onChooseInput: model.chooseInput,
            activeID: model.activeSegmentID,
            onSelect: model.play
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.task == .transcribe && model.mode == .precise
                && model.speakerChoice != SpeakerChoice.off {
                HStack(spacing: 18) {
                    Toggle("擴大短回應重聽", isOn: $model.recoverReplies)
                        .help("繁中精確模式分辨出兩人以上時，會自動重聽「嗯」和「OK」。勾選後也會檢查重複語句和分段交界。")
                    if model.hasOverlapModel {
                        Toggle("分離重疊語音", isOn: $model.separateOverlap)
                            .help("分離兩人同時說話的片段，強化較小的人聲再重聽。插話可能標為未知講者，請核對原音。")
                    }
                    Text("實驗功能，會增加轉錄時間").foregroundStyle(.secondary)
                }
                .toggleStyle(.checkbox)
                .font(.callout)
                .disabled(isBusy)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
        }
        // 檔案拖到視窗上時，中間整塊變色，表示放開就會收下。
        .overlay {
            if isDropTargeted, !model.isRunning, !model.isLive {
                Color.accentColor.opacity(0.12).ignoresSafeArea().allowsHitTesting(false)
            }
        }
        .background(Color(nsColor: .textBackgroundColor), ignoresSafeAreaEdges: .all)
    }

    // MARK: - 下方：狀態

    private var statusBar: some View {
        HStack(spacing: 10) {
            if model.playback.isLoaded {
                PlaybackControls(playback: model.playback)
            }
            if model.currentInboxFile != nil {
                Label("手機傳來", systemImage: "iphone")
                    .foregroundStyle(.secondary)
            }
            if model.isRunning {
                if let progress = model.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(width: 120)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            if case .failed(let message) = model.phase {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else {
                Text(model.stageText)
                    .foregroundStyle(.secondary)
                if !model.sideStageText.isEmpty {
                    Text("· \(model.sideStageText)")
                        .foregroundStyle(.tertiary)
                }
            }
            if let issue = model.speakerSaveIssue {
                Text(issue).foregroundStyle(.orange).lineLimit(1).help(issue)
            }
            ForEach(model.notices, id: \.self) { notice in
                Text(notice).foregroundStyle(.orange)
            }
            if !model.inboxQueue.isEmpty {
                Text("還有 \(model.inboxQueue.count) 個手機音檔待轉")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if model.isCheckingUpdates {
                HStack(spacing: 4) {
                    ProgressView()
                        .controlSize(.small)
                    Text("檢查中…")
                        .foregroundStyle(.secondary)
                }
            } else {
                Button {
                    model.checkForUpdates(manual: true)
                } label: {
                    Label("檢查更新", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("目前版本 \(AppModel.currentAppVersion)，檢查 GitHub 是否有新版本")
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 40)
    }
}

/// 工具列下面各列共用的尺寸。
enum RowMetrics {
    /// 列與列、按鈕與按鈕之間的距離。
    static let gap: CGFloat = 8
    /// 更新橫幅的高度。
    static let height: CGFloat = 40
    /// 音檔與講者那一行，按鈕裡內容的高度。圖示有高有扁，固定後每顆按鈕才會一樣高。
    static let contentHeight: CGFloat = 16
}

/// 音檔與講者那一行右邊的圖示按鈕：同寬同高，滑鼠移上去顯示說明。
struct InfoIconButton: View {
    let title: String
    let symbol: String
    var help: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 20, height: RowMetrics.contentHeight)
        }
        .accessibilityLabel(title)
        .help(help ?? title)
    }
}

extension View {
    /// 工具列裡的一顆選單按鈕：只留文字和箭頭，底由工具列的玻璃提供。選單看不出意思時，前面加欄位名稱。
    func toolbarMenu(_ name: String? = nil, isDisabled: Bool) -> some View {
        HStack(spacing: 2) {
            if let name { Text(name).foregroundStyle(.secondary) }
            labelsHidden().labelStyle(.titleAndIcon).pickerStyle(.menu).buttonStyle(.borderless)
        }
        .fixedSize()
        .padding(.horizontal, 8)
        .disabled(isDisabled)
    }
}

struct TranscriptList: View {
    let segments: [TranscriptSegment]
    let isFinal: Bool
    let isRunning: Bool
    let hasInput: Bool
    let task: WorkTask
    let mode: EngineKind
    let onChooseInput: () -> Void
    /// 正在播放的那一句，標上底色。
    let activeID: UUID?
    let onSelect: (TranscriptSegment) -> Void

    var body: some View {
        if segments.isEmpty {
            emptyState
        } else {
            let colors = SpeakerPalette.colors(for: segments)
            ScrollViewReader { proxy in
                List(segments) { segment in
                    SegmentRow(segment: segment, speakerColor: segment.speaker.flatMap { colors[$0] } ?? .secondary, isActive: segment.id == activeID)
                        .id(segment.id)
                        .contentShape(Rectangle())
                        // 點一下只播這一句，播到句尾自動停。
                        .onTapGesture { onSelect(segment) }
                        .contextMenu {
                            Button("播放這句") { onSelect(segment) }
                            Button("拷貝這句") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(segment.text, forType: .string)
                            }
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(segment.id == activeID ? Color.accentColor.opacity(0.16) : Color.clear)
                                .padding(.horizontal, 6)
                        )
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onChange(of: segments.count) {
                    // 轉錄中自動捲到最新一句。
                    guard isRunning, !isFinal, let last = segments.last else { return }
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    /// 還沒有逐字稿時的空白處，也是選音檔的地方：還沒選檔案時，點一下開啟檔案，或直接拖進來。
    @ViewBuilder
    private var emptyState: some View {
        if isRunning {
            hint(symbol: "text.alignleft", "辨識出來的文字會出現在這裡")
        } else if task == .live {
            // 字幕模式只有小字能點，免得想看字幕卻誤開選檔視窗。
            VStack(spacing: 8) {
                hint(symbol: "captions.bubble", "按「開始字幕」").fixedSize()
                Button("或拖入音檔、影片轉成逐字稿", action: onChooseInput)
                    .buttonStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .help("點一下選擇檔案")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if hasInput {
            // 已經有檔案就不能點，免得誤開選檔視窗；要換檔點檔名，或按叉號清除。
            hint(symbol: "text.alignleft", "按「開始轉錄」", detail: modeDetail)
        } else {
            Button(action: onChooseInput) {
                hint(symbol: "arrow.down.doc", "把音檔或影片拖到這裡", detail: modeDetail ?? "或點一下選擇檔案")
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var modeDetail: String? {
        switch mode {
        case .standard: "使用 Qwen 台灣版，與精確模式共用約 2.2 GB 的模型。"
        case .precise: "比對 Qwen 與 Apple 語音，重聽有疑問的短詞與漏字，Apple Intelligence 只核對字數與讀音相同的詞，保留口語和重複。"
        case .fast, .accurate: nil
        }
    }

    private func hint(symbol: String, _ title: String, detail: String? = nil) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title).foregroundStyle(.secondary)
            if let detail {
                Text(detail).font(.callout).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SegmentRow: View {
    let segment: TranscriptSegment
    let speakerColor: Color
    let isActive: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(Exporter.clock(segment.start))
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(isActive ? Color.accentColor : Color(nsColor: .tertiaryLabelColor))
            // 分講者完成後才補上講者。
            if let speaker = segment.speaker {
                Text(speaker)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(speakerColor)
                    .lineLimit(1)
                    .frame(width: 56, alignment: .leading)
                    .help(speaker)
            }
            // 不開文字選取：選取會吃掉點擊，點句子播放就失效。要拷貝用右鍵「拷貝這句」或匯出檔。
            Text(segment.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
    }
}

/// 底部的播放／暫停與時間。空白鍵也能播放／暫停。
struct PlaybackControls: View {
    let playback: AudioPlayback

    var body: some View {
        HStack(spacing: 8) {
            Button(action: playback.togglePlayPause) {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 14)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.space, modifiers: [])
            .help(playback.isPlaying ? "暫停（空白鍵）" : (playback.clip == nil ? "播放（空白鍵）；點逐字稿的某一句就只播那句" : "重播或繼續播這一句（空白鍵）"))

            Text("\(Exporter.clock(playback.currentTime)) / \(Exporter.clock(playback.duration))")
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }
}

enum SpeakerPalette {
    static let colors: [Color] = [
        Color(red: 0.75, green: 0.38, blue: 0.27),
        Color(red: 0.16, green: 0.47, blue: 0.50),
        Color(red: 0.42, green: 0.36, blue: 0.64),
        Color(red: 0.55, green: 0.48, blue: 0.20),
        Color(red: 0.62, green: 0.30, blue: 0.48),
        Color(red: 0.25, green: 0.45, blue: 0.30),
    ]

    static func color(at index: Int) -> Color { colors[index % colors.count] }

    /// 照第一次開口的順序決定顏色，改名後顏色不變。
    static func colors(for segments: [TranscriptSegment]) -> [String: Color] {
        segments.reduce(into: [:]) { result, segment in
            guard let speaker = segment.speaker, result[speaker] == nil else { return }
            result[speaker] = color(at: result.count)
        }
    }
}

/// 偵測到 GitHub 有新版時，在工具列下面顯示的提示列。
private struct UpdateBannerRow: View {
    let release: ReleaseInfo
    let onShowDetails: () -> Void
    let onDownload: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .frame(width: 18)
                .foregroundStyle(Color.accentColor)
            Text("有新版本 Lisvo \(release.version.description)")
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("查看更新", action: onShowDetails)
                .buttonStyle(.bordered)
            Button("前往下載", action: onDownload)
                .buttonStyle(.borderedProminent)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("暫時隱藏此提示")
        }
        .padding(.horizontal, 12)
        .frame(height: RowMetrics.height)
        .glassEffect(.regular, in: .capsule)
    }
}

/// 更新視窗裡的版本說明：標題、項目符號、粗體與連結都照樣式顯示，不露出 Markdown 記號。
private struct ReleaseNotesText: View {
    let lines: [ReleaseNotes.Line]

    var body: some View {
        if lines.isEmpty {
            Text("詳情請見 GitHub 發佈頁面。")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    switch line.kind {
                    case .heading:
                        Text(line.text).font(.headline)
                    case .bullet:
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("•").foregroundStyle(.secondary)
                            Text(line.text)
                        }
                    case .text:
                        Text(line.text)
                    }
                }
            }
        }
    }
}

/// 檢查更新的結果彈窗（新版本詳情、已是最新、錯誤訊息）。
private struct UpdateDialogView: View {
    let state: UpdateDialogState
    let onOpenRelease: (URL) -> Void
    let onSkip: (ReleaseInfo) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch state {
            case .available(let current, let release):
                availableBody(current: current, release: release)
            case .upToDate(let version):
                messageBody(
                    symbol: "checkmark.circle.fill",
                    symbolColor: .green,
                    title: "目前已是最新版本（\(version)）",
                    message: "你使用的 Lisvo 已經是 GitHub 上最新的公開版本。"
                ) {
                    Button("好", action: onClose)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                }
            case .failed(let message):
                messageBody(
                    symbol: "exclamationmark.triangle.fill",
                    symbolColor: .orange,
                    title: "檢查更新失敗",
                    message: message
                ) {
                    Button("打開下載頁") {
                        onOpenRelease(UpdateChecker.defaultReleasesPage)
                        onClose()
                    }
                    Button("好", action: onClose)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    @ViewBuilder
    private func availableBody(current: SemanticVersion, release: ReleaseInfo) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 28))
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("有新版本可用")
                    .font(.headline)
                Text("目前版本 \(current.description) → 新版本 \(release.version.description)")
                    .foregroundStyle(.secondary)
            }
        }

        ScrollView {
            ReleaseNotesText(lines: ReleaseNotes.lines(from: release.notes))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .frame(minHeight: 110, maxHeight: 200)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )

        HStack {
            Button("略過此版本") {
                onSkip(release)
            }
            Spacer()
            Button("稍後再說", action: onClose)
                .keyboardShortcut(.cancelAction)
            if let downloadURL = release.downloadURL {
                Button("下載 ZIP") {
                    onOpenRelease(downloadURL)
                    onClose()
                }
            }
            Button("前往發佈頁") {
                onOpenRelease(release.releaseURL)
                onClose()
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    private func messageBody<Actions: View>(
        symbol: String,
        symbolColor: Color,
        title: String,
        message: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 26))
                .foregroundStyle(symbolColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(message)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        HStack {
            Spacer()
            actions()
        }
    }
}
