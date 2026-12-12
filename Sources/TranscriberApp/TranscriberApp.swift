import AppKit
import SwiftUI
import TranscriberCore

@main
struct TranscriberApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("聽字", id: "main") {
            ContentView()
                .environment(model)
                .onAppear { appDelegate.model = model }
        }
        .defaultSize(width: 760, height: 680)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("檢查更新…") { model.checkForUpdates(manual: true) }
                    .disabled(model.isCheckingUpdates)
                Toggle("啟動時自動檢查更新", isOn: Bindable(model).autoCheckUpdates)
            }
            // 不放在「新增」位置：macOS 開檔或重新啟動 App 時會自動觸發「新增」，會意外跳出選檔視窗。
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .importExport) {
                Button("打開音檔…") { model.chooseInput() }
                    .keyboardShortcut("o")
                    .disabled(model.isRunning)
                Button("打開 iCloud 收件資料夾") { model.revealInbox() }
                    .disabled(model.inbox == nil)
                Divider()
                Button(model.isLive ? "停止即時字幕" : "開始即時字幕") { model.toggleLive() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(model.isRunning || model.isStartingLive)
            }
        }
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
