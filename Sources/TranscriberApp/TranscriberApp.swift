import AppKit
import SwiftUI
import TranscriberCore

@main
struct TranscriberApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("聽字", id: "main") {
            ContentView()
                .environment(model)
                .onAppear {
                    appDelegate.model = model
                    appDelegate.openMainWindow = { openWindow(id: "main") }
                }
        }
        .defaultSize(width: 760, height: 680)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("關於聽字") { AboutPanel.show() }
            }
            CommandGroup(after: .appInfo) {
                Button("檢查更新…") { model.updates.check(manual: true) }
                    .disabled(model.updates.isChecking)
                Button("記住的聲音…") { model.isShowingVoices = true }
                Toggle("啟動時自動檢查更新", isOn: Bindable(model.updates).checksAutomatically)
            }
            // 不放在「新增」位置：macOS 開檔或重新啟動 App 時會自動觸發「新增」，會意外跳出選檔視窗。
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .importExport) {
                Button("打開音檔…") { model.chooseInput() }
                    .keyboardShortcut("o")
                    .disabled(model.isRunning)
                Button("打開逐字稿資料夾") { model.revealOutputDirectory() }
                Button("打開 iCloud 收件資料夾") { model.inbox.reveal() }
                    .disabled(model.inbox.folders == nil)
                Divider()
                Button(model.isLive ? "停止即時字幕" : "開始即時字幕") { model.toggleLive() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(model.isRunning || model.isStartingLive)
            }
        }

        Settings { SettingsView().environment(model) }
    }
}

/// 「關於」視窗。系統的版權欄位只能放純文字，所以把版權那一行放到可以點的說明欄，連到產品頁。
@MainActor
enum AboutPanel {
    /// 網站會依瀏覽器語言顯示中文或英文版。
    static let productPage = URL(string: "https://archcross.com/tools/lisvo/")!

    static func show() {
        let copyright = Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String ?? "ArchCross"
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        let credits = NSAttributedString(string: copyright, attributes: [
            .link: productPage,
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .paragraphStyle: centered,
        ])
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: credits,
            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): "",
        ])
    }
}

/// 處理從 Finder「打開方式」或拖到 Dock 圖示送進來的檔案。
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor var model: AppModel? {
        didSet {
            guard let model, let pending = pendingURL else { return }
            model.setInput(pending)
            pendingURL = nil
        }
    }

    /// 關掉主視窗後選「取消」時，把主視窗叫回來。
    @MainActor var openMainWindow: (() -> Void)?
    /// 等字幕收尾最多幾秒。超過就直接結束，草稿還在，下次打開會救回。
    private static let quitTimeout = 30
    @MainActor private var isWaitingToQuit = false

    /// App 還沒開好視窗前就收到檔案時先記著。
    @MainActor private var pendingURL: URL?

    @MainActor
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: SupportedMedia.isSupported) else { return }
        if let model {
            model.setInput(url)
        } else {
            pendingURL = url
        }
        NSApp.activate()
    }

    /// 這不是文件型 App，啟動或點 Dock 圖示時不要建立「未命名文件」。
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        false
    }

    /// 還有字幕或轉錄在進行時先問，不要直接結束。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, !isWaitingToQuit, let blocker = model.quitBlocker else { return .terminateNow }
        let alert = NSAlert()
        switch blocker {
        case .live:
            alert.messageText = "即時字幕還在進行"
            alert.informativeText = "結束前會先停止字幕，並把目前的內容存成逐字稿。"
            alert.addButton(withTitle: "存檔並結束")
        case .transcribing(originalSaved: true):
            alert.messageText = "逐字稿還在潤飾或命名"
            alert.informativeText = "原稿已經存檔。現在結束只會少掉潤飾版與內容命名。"
            alert.addButton(withTitle: "結束")
        case .transcribing(originalSaved: false):
            alert.messageText = "轉錄還沒完成"
            alert.informativeText = "現在結束不會留下逐字稿，要重新轉錄。原始音檔不受影響。"
            alert.addButton(withTitle: "結束")
        }
        alert.addButton(withTitle: "取消")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else {
            if !sender.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) { openMainWindow?() }
            return .terminateCancel
        }
        guard case .live = blocker else { return .terminateNow }

        isWaitingToQuit = true
        // 存完或逾時，先到的那個結束 App；另一個回來時 App 已經不在了。
        Task {
            await model.finishLiveBeforeQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task {
            try? await Task.sleep(for: .seconds(Self.quitTimeout))
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
