import SwiftUI
import TranscriberCore

/// 「聽字 > 設定」（⌘,）：很少改、改一次就一直沿用的項目放這裡，主畫面保持簡單。
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let vocabulary = Vocabulary(model.vocabularyText)
        Form {
            Section {
                LabeledContent("逐字稿存到") {
                    Text(model.outputDisplayPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(model.outputDisplayPath)
                }
                HStack {
                    Spacer()
                    if model.outputDirectory.path != AppModel.defaultOutputDirectory.path {
                        Button("恢復預設") { model.outputDirectory = AppModel.defaultOutputDirectory }
                    }
                    Button("更改…", action: model.chooseOutputDirectory)
                }
            } footer: {
                Text("之後的逐字稿都存到這裡，以前的檔案不會搬動。iPhone 傳來的音檔固定存到 iCloud 雲碟的「Lisvo/逐字稿」。")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                TextEditor(text: $model.vocabularyText)
                    .font(.body)
                    .frame(height: 110)
                    .accessibilityLabel("我的詞庫")
            } header: {
                Text("我的詞庫（精確模式）")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("放同事的英文名、部門名和專用術語，用換行或頓號分開。修改逐字稿時確認過的詞也會加到最前面。每個詞 2 到 20 個字，轉錄時使用前 \(Vocabulary.limit) 個。下次轉錄時會多聽一次錄音，只在聽起來相符時改成這些詞。詞彙只存在這台 Mac。")
                    if vocabulary.ignored > 0 {
                        Text("有 \(vocabulary.ignored) 個詞太長、太短、重複或超過數量，不會使用。").foregroundStyle(.orange)
                    } else if !vocabulary.terms.isEmpty {
                        Text("目前會使用 \(vocabulary.terms.count) 個詞。")
                    }
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
