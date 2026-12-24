import SwiftUI

/// 「聽字 > 設定」（⌘,）：很少改、改一次就一直沿用的項目放這裡，主畫面保持簡單。
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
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
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
