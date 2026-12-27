import SwiftUI
import TranscriberCore

/// 逐字稿的一句。點文字播放；滑鼠移上去時，句尾才出現修改按鈕。
struct SegmentRow: View {
    @Environment(AppModel.self) private var model
    let segment: TranscriptSegment
    let speakerColor: Color
    let isActive: Bool
    let onSelect: () -> Void
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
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
                if model.correction?.id == segment.id {
                    SegmentEditor(onReplay: onSelect)
                } else {
                    // 不開文字選取：選取會吃掉點擊，點句子播放就失效。要拷貝用右鍵「拷貝這句」或匯出檔。
                    HStack(alignment: .lastTextBaseline, spacing: 4) {
                        Text(segment.text)
                        editButton
                        Spacer(minLength: 0)
                    }
                }
            }
            if model.termSuggestion?.id == segment.id {
                TermSuggestionBar()
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        // 點一下只播這一句，播到句尾自動停。修改中點空白處不重播。
        .onTapGesture {
            if model.correction?.id != segment.id { onSelect() }
        }
        .onHover { isHovering = $0 }
        .accessibilityAction(named: "修改這句") { model.beginCorrection(segment) }
    }

    /// 平常只留位置、不顯示，出現時文字才不會移動。
    private var editButton: some View {
        let isVisible = isHovering && model.canCorrect
        return Button { model.beginCorrection(segment) } label: {
            Image(systemName: "pencil")
                .frame(width: 24, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help("修改這句")
        .accessibilityLabel("修改這句")
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(isVisible)
    }
}

/// 直接在原位置改字。Return 存檔，Esc 取消。
private struct SegmentEditor: View {
    @Environment(AppModel.self) private var model
    let onReplay: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("修改這一句", text: Binding(
                get: { model.correction?.text ?? "" },
                set: {
                    model.correction?.text = $0
                    model.correction?.issue = nil
                }
            ), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(model.saveCorrection)
                .onExitCommand { model.correction = nil }
            if let issue = model.correction?.issue {
                Text(issue).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("存檔", action: model.saveCorrection).buttonStyle(.borderedProminent)
                Button("取消") { model.correction = nil }
                Button("再聽一次", action: onReplay)
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { isFocused = true }
        .onChange(of: isFocused) {
            guard isFocused else { return }
            // 系統取得焦點後會全選，直接打字會蓋掉整句，所以等它選完再把游標移到句尾。
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                let window = NSApp.keyWindow ?? NSApp.mainWindow
                guard let editor = window?.firstResponder as? NSTextView, !editor.hasMarkedText() else { return }
                let end = (editor.string as NSString).length
                if editor.selectedRange() == NSRange(location: 0, length: end) {
                    editor.setSelectedRange(NSRange(location: end, length: 0))
                }
            }
        }
    }
}

/// 改完後問要不要記住這個詞。不自動加入：改語氣或補漏字的內容放進詞庫，之後反而會帶錯。
private struct TermSuggestionBar: View {
    @Environment(AppModel.self) private var model
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("以後認得這個詞").foregroundStyle(.secondary)
                TextField("詞", text: Binding(
                    get: { model.termSuggestion?.term ?? "" },
                    set: {
                        model.termSuggestion?.term = $0
                        model.termSuggestion?.issue = nil
                    }
                ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 160)
                    .focused($isFocused)
                    .onSubmit(model.addSuggestedTerm)
                    .onExitCommand { model.termSuggestion = nil }
                Button("加入詞庫", action: model.addSuggestedTerm)
                Button("這次不用") { model.termSuggestion = nil }
            }
            .controlSize(.small)
            if let issue = model.termSuggestion?.issue {
                Text(issue).font(.callout).foregroundStyle(.red)
            }
        }
        .font(.callout)
        .onChange(of: isFocused) { model.isTypingTerm = isFocused }
        .onDisappear { model.isTypingTerm = false }
        .help("只存在這台 Mac，下次用精確模式轉錄時會用上。")
    }
}
