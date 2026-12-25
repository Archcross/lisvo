import SwiftUI
import TranscriberCore

/// 轉錄完成後的講者，一位一顆按鈕，點了改名；太多時左右捲動。
struct SpeakerChips: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: RowMetrics.gap) {
                ForEach(Array(model.speakers.enumerated()), id: \.element) { index, speaker in
                    SpeakerChip(speaker: speaker, color: SpeakerPalette.color(at: index))
                }
            }
        }
        .scrollIndicators(.never)
    }
}

/// 需要時驗證身分後認人，以及管理記住的聲音。
struct SpeakerActions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.isIdentifying {
                ProgressView().controlSize(.small)
            } else if model.canIdentify {
                InfoIconButton(title: "辨認講者", symbol: "touchid", help: "辨認講者：驗證身分後，和記住的聲音比對") { model.identifySpeakers() }
            }
            InfoIconButton(title: "記住的聲音", symbol: "person.badge.key", help: "管理記住的聲音") { model.isShowingVoices = true }
        }
    }
}

private struct SpeakerChip: View {
    @Environment(AppModel.self) private var model
    let speaker: String
    let color: Color
    @State private var isEditing = false

    var body: some View {
        let suggestion = model.speakerSuggestions[speaker]
        Button { isEditing = true } label: {
            HStack(spacing: 6) {
                Text(speaker).foregroundStyle(color).fontWeight(.medium)
                if let suggestion { Text("可能是\(suggestion)？") }
                Image(systemName: "pencil").foregroundStyle(.secondary).imageScale(.small)
            }
            .lineLimit(1)
            .frame(height: RowMetrics.contentHeight)
        }
        .help("改名")
        .popover(isPresented: $isEditing, arrowEdge: .bottom) {
            SpeakerNameEditor(speaker: speaker, suggestion: suggestion) { isEditing = false }
        }
    }
}

private struct SpeakerNameEditor: View {
    @Environment(AppModel.self) private var model
    let speaker: String
    let onClose: () -> Void
    @State private var name: String
    @State private var saveError: String?
    @AppStorage("rememberVoice") private var remember = false

    init(speaker: String, suggestion: String?, onClose: @escaping () -> Void) {
        self.speaker = speaker
        self.onClose = onClose
        // 還是「講者 1」時留空，直接打名字就好。
        _name = State(initialValue: suggestion ?? (AppModel.isUnnamed(speaker) ? "" : speaker))
    }

    var body: some View {
        let canRemember = model.canRemember(speaker)
        VStack(alignment: .leading, spacing: 10) {
            Text("\(speaker)是誰？").font(.headline)
            TextField("名字", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            if let saveError {
                Text(saveError).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("記住這個人的聲音，下次可以認出來", isOn: $remember)
                .disabled(!canRemember)
            Text(canRemember
                ? "聲紋加密後只存在這台 Mac。記住別人的聲音前，請先取得對方同意。"
                : "這位講者說話不到 \(Int(VoiceMatcher.minimumSeconds)) 秒，聲紋不夠穩定，不能記住。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消", action: onClose).keyboardShortcut(.cancelAction)
                Button("儲存", action: save)
                    .buttonStyle(.borderedProminent)
                    .disabled(AppModel.cleanName(name).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    private func save() {
        guard !AppModel.cleanName(name).isEmpty else { return }
        if model.renameSpeaker(speaker, to: name, remember: remember && model.canRemember(speaker)) {
            onClose()
        } else {
            saveError = model.speakerSaveIssue ?? "講者已變更，請重新選擇。"
        }
    }
}

/// 記住的聲音。打開時要驗證身分，關掉就從記憶體清除。
struct VoicesSheet: View {
    @Environment(AppModel.self) private var model
    @State private var people: [(name: String, count: Int)] = []
    @State private var message = "驗證身分中…"
    @State private var isConfirmingClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("記住的聲音").font(.headline)
            if people.isEmpty {
                Text(message)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(people, id: \.name) { person in
                            HStack {
                                Text(person.name)
                                Spacer()
                                Text("\(person.count) 份聲紋").foregroundStyle(.secondary)
                                Button { remove(person.name) } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless)
                                    .help("忘記\(person.name)的聲音")
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
                .frame(minHeight: 120, maxHeight: 280)
            }
            Text("聲紋用這台 Mac 的安全晶片加密，複製到別台電腦也解不開。重置或更換這台 Mac 後要重新記。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("全部刪除…", role: .destructive) { isConfirmingClear = true }
                    .disabled(model.vault.isEmpty)
                Spacer()
                Button("完成") { model.isShowingVoices = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .task { await load { try await model.vault.records(reason: "查看記住的聲音") } }
        .confirmationDialog("刪除所有記住的聲音？", isPresented: $isConfirmingClear) {
            Button("全部刪除", role: .destructive) {
                Task { await load { try model.vault.removeAll(); return [] } }
            }
        } message: {
            Text("刪除後無法復原。逐字稿裡已經改好的名字不受影響。")
        }
    }

    private func remove(_ name: String) {
        Task { await load { try await model.vault.remove(name: name, reason: "刪除\(name)的聲音") } }
    }

    private func load(_ work: () async throws -> [VoiceRecord]) async {
        do {
            let records = try await work()
            people = Dictionary(grouping: records, by: \.name).map { ($0.key, $0.value.count) }.sorted { $0.name < $1.name }
            message = "還沒有記住任何人。轉錄完成後點講者改名，就可以選擇記住聲音。"
        } catch {
            // 刪除時按取消，名單照舊顯示。
            message = error.localizedDescription
        }
        model.refreshVault()
    }
}
