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
        VStack(spacing: 0) {
            controls
                .padding(16)
            transcript
            statusBar
        }
        // 轉錄那一列要放得下：膠囊、模式、語言、講者、潤飾、開始轉錄（約 720 點），再窄會擠壓換行。
        .frame(minWidth: 760, minHeight: 560)
        .background(Color(nsColor: .windowBackgroundColor))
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

    // MARK: - 上方：輸入、輸出、選項

    /// 上方各列用同一種外觀（見 ControlRow）：更新橫幅（有新版時）、轉錄或字幕（用膠囊切換）、音檔（選好後才有）、講者（轉完有分講者時）。
    private var controls: some View {
        @Bindable var model = model
        return VStack(spacing: RowMetrics.gap) {
            if let release = model.availableUpdate {
                UpdateBannerRow(
                    release: release,
                    onShowDetails: model.showAvailableUpdateDetails,
                    onDownload: { model.openReleasePage(release.releaseURL) },
                    onDismiss: model.dismissUpdateBanner
                )
            }
            taskRow
            fileRow
            if !model.speakers.isEmpty { SpeakerRow() }
        }
    }

    /// 正在處理的音檔，點一下可以換檔；完成後右邊出現打開逐字稿的按鈕。
    /// 還沒選檔案時不顯示，選檔在中間的空白處。輸出位置在「設定」裡改。
    @ViewBuilder
    private var fileRow: some View {
        let input = model.task == .transcribe ? model.inputURL : nil
        if input != nil || model.resultFolder != nil {
            HStack(spacing: 0) {
                if let input {
                    FileRow(symbol: model.inputFromInbox ? "iphone" : "waveform", title: "音檔", value: input.lastPathComponent)
                        .onTapGesture(perform: model.chooseInput)
                        .help("點一下換檔案")
                } else if let folder = model.resultFolder {
                    // 即時字幕沒有音檔，存好後顯示逐字稿的名稱。
                    FileRow(symbol: "checkmark.circle", title: "完成", value: folder.lastPathComponent)
                }
                if model.resultFolder != nil {
                    Button(action: model.openResult) {
                        Image(systemName: "arrow.up.forward.app")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("打開逐字稿資料夾")
                    .help("打開逐字稿資料夾")
                    .padding(.trailing, 12)
                }
            }
            .rowBackground()
            .disabled(model.isRunning)
        }
    }

    /// 左邊的膠囊切換轉錄或字幕，右邊是選中那一組的設定和開始／停止按鈕。
    private var taskRow: some View {
        HStack(spacing: 12) {
            TaskSwitch(selection: model.task, isLocked: model.isRunning || model.isLive) { model.chosenTask = $0 }
            switch model.task {
            case .transcribe: transcribeControls
            case .live: liveControls
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 12)
        .frame(height: RowMetrics.height)
        .rowBackground()
    }

    /// 檔案轉錄的設定。選單內容本身看得出意思（「中文（台灣）」「自動判斷人數」），不另加欄位名稱。
    private var transcribeControls: some View {
        @Bindable var model = model
        return TaskControls {
            Group {
                Picker("模式", selection: $model.mode) {
                    ForEach(EngineKind.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("快速：Mac 內建辨識。精準：Whisper 模型。")

                Picker("語言", selection: $model.language) {
                    ForEach(model.languageOptions) { Text($0.displayName).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .help("音檔裡說話的語言。精準模式可以自動偵測。")

                Picker("講者", selection: $model.speakerChoice) {
                    ForEach(SpeakerChoice.options, id: \.self) { Text(SpeakerChoice.label($0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()

                Toggle("AI 潤飾", isOn: $model.polish)
                    .toggleStyle(.checkbox)
                    .fixedSize()
                    .help("用 Mac 內建 AI 修錯字、補標點、刪口頭禪。另存一份，原文不變。")
            }
            .disabled(model.isRunning || model.isLive)
        } trailing: {
            if model.isRunning {
                RowActionButton(title: "停止", isStop: true, action: model.stop)
                    .keyboardShortcut(.cancelAction)
            } else {
                RowActionButton(title: "開始轉錄", isStop: false, action: model.start)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canStart)
            }
        }
    }

    /// 即時字幕的設定：聽哪裡的聲音、什麼語言、要不要翻譯。
    /// 兩個語言選單看不出哪個是哪個，前面加「聽」「譯成」。
    private var liveControls: some View {
        @Bindable var model = model
        return TaskControls {
            Group {
                Picker("來源", selection: $model.liveAudio) {
                    ForEach(LiveAudioSource.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .help("電腦聲音：網頁、影片、線上會議。麥克風：現場演講、面對面談話。")
                FieldLabel("聽")
                Picker("聽", selection: $model.liveSource) {
                    ForEach(AppModel.liveSourceOptions) { Text($0.displayName).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .help("說話的語言。Mac 內建即時辨識不能自動偵測，要先選。")
                FieldLabel("譯成")
                Picker("譯成", selection: $model.liveTranslation) {
                    ForEach(model.liveTranslationOptions) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .help("用 Mac 內建翻譯在本機翻譯；第一次用某組語言時會請你下載語言包。中英互譯（聽中文時才有）：同時聽中文和英文，中文翻成英文、英文翻成中文。")
            }
            .disabled(model.isLive || model.isRunning)
        } trailing: {
            if model.isLive {
                RowActionButton(title: "停止字幕", isStop: true, action: model.toggleLive)
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isStartingLive)
            } else {
                RowActionButton(title: "開始字幕", isStop: false, action: model.toggleLive)
                    .disabled(model.isRunning)
                    .help(model.liveAudio.help)
            }
        }
    }

    // MARK: - 中間：逐字稿

    private var transcript: some View {
        TranscriptList(
            segments: model.segments,
            isFinal: model.isFinalized,
            // 即時字幕時也算「進行中」：顯示等待提示、新句子出現時自動捲到底。
            isRunning: model.isRunning || model.isLive,
            hasInput: model.inputURL != nil || model.isLive,
            task: model.task,
            onChooseInput: model.chooseInput,
            activeID: model.activeSegmentID,
            onSelect: model.play
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 檔案拖到視窗上時，中間整塊變色，表示放開就會收下。
        .overlay {
            if isDropTargeted, !model.isRunning, !model.isLive {
                Color.accentColor.opacity(0.12).allowsHitTesting(false)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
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

/// 上方各列共用的尺寸。
enum RowMetrics {
    /// 列與列之間的距離。
    static let gap: CGFloat = 8
    static let height: CGFloat = 40
}

/// 主視窗上方每一列的共同外觀：淡底色圓角色塊（不加框線）、固定列高，
/// 左邊是固定寬度的圖示和兩個字的標題，中間放內容，右邊放這一列的按鈕。各列的標題和按鈕因此上下對齊。
struct ControlRow<Content: View, Trailing: View>: View {
    let symbol: String
    let title: String
    var showsBackground = true
    @ViewBuilder let content: Content
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .frame(width: 18)
                .foregroundStyle(.secondary)
            Text(title)
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .leading)
            HStack(spacing: 10) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, 12)
        .frame(height: RowMetrics.height)
        .rowBackground(visible: showsBackground)
    }
}

extension View {
    /// 一列的底色。
    func rowBackground(visible: Bool = true) -> some View {
        background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(visible ? 0.05 : 0))
        )
    }
}

extension ControlRow where Trailing == EmptyView {
    init(symbol: String, title: String, showsBackground: Bool = true, @ViewBuilder content: () -> Content) {
        self.init(symbol: symbol, title: title, showsBackground: showsBackground, content: content, trailing: { EmptyView() })
    }
}

/// 轉錄／字幕的膠囊切換。進行中鎖住，避免切走後找不到停止鈕。
struct TaskSwitch: View {
    let selection: WorkTask
    let isLocked: Bool
    let onSelect: (WorkTask) -> Void
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 0) {
            ForEach(WorkTask.allCases) { task in
                let isSelected = task == selection
                Button { withAnimation(.snappy(duration: 0.2)) { onSelect(task) } } label: {
                    Text(task.label)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .frame(width: 48, height: 24)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Color(nsColor: .controlBackgroundColor))
                                    .shadow(color: .black.opacity(0.14), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "選中", in: namespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isLocked && !isSelected)
                .help(isLocked && !isSelected ? "先停止目前的工作才能切換" : task.help)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.08)))
    }
}

/// 膠囊右邊的內容：設定靠左，開始／停止按鈕靠右。
struct TaskControls<Content: View, Trailing: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 10) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
        trailing
    }
}

/// 列內選單前面的欄位名稱（例如「聽」「譯成」）。
struct FieldLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).foregroundStyle(.secondary)
    }
}

/// 每一列右邊的開始／停止按鈕：同樣寬度、同樣樣式。開始用強調色，停止用一般按鈕。
struct RowActionButton: View {
    static var width: CGFloat { 72 }

    let title: String
    let isStop: Bool
    let action: () -> Void

    var body: some View {
        if isStop {
            Button(role: .cancel, action: action) { label }
                .buttonStyle(.bordered)
        } else {
            Button(action: action) { label }
                .buttonStyle(.borderedProminent)
        }
    }

    private var label: some View {
        Text(title).frame(minWidth: Self.width)
    }
}

/// 「圖示 標題 檔名」，排法同 ControlRow，底色由外層那一條畫。
struct FileRow: View {
    let symbol: String
    let title: String
    let value: String

    var body: some View {
        ControlRow(symbol: symbol, title: title, showsBackground: false) {
            Text(value)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .contentShape(Rectangle())
    }
}

struct TranscriptList: View {
    let segments: [TranscriptSegment]
    let isFinal: Bool
    let isRunning: Bool
    let hasInput: Bool
    let task: WorkTask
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

    /// 還沒有逐字稿時的空白處，也是選音檔的地方：點一下開啟檔案，或直接拖進來。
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
        } else {
            Button(action: onChooseInput) {
                Group {
                    if hasInput {
                        hint(symbol: "text.alignleft", "按「開始轉錄」", detail: "點一下可以換檔案")
                    } else {
                        hint(symbol: "arrow.down.doc", "把音檔或影片拖到這裡", detail: "或點一下選擇檔案")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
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
            // 快速模式轉錄中還沒有講者，等分講者完成才補上；精準模式一開始就有。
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

/// 偵測到 GitHub 有新版時，在控制列最上方顯示的提示列，外觀與 ControlRow 一致。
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
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.accentColor.opacity(0.12))
        )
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
