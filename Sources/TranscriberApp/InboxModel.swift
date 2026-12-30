import AppKit
import Foundation
import Observation
import TranscriberCore

/// iPhone 收件（iCloud）：看著收件資料夾，有新音檔就請 AppModel 轉錄。
@MainActor
@Observable
final class InboxModel {
    /// iPhone 分享過來的音檔所在的 iCloud 資料夾；沒開 iCloud 雲碟時是 nil，這個功能整個不啟用。
    let folders: InboxFolders?
    /// 已經同步完整、排隊等著轉的手機音檔。
    private(set) var queue: [URL] = []
    /// 正在轉的手機音檔。
    private(set) var currentFile: URL?

    @ObservationIgnored private weak var app: AppModel?
    private var scanner = InboxScanner()
    /// 這次開著 App 期間轉失敗或被停止的手機音檔。留在收件資料夾，下次開 App 再試，這次不自動重試，避免一直失敗一直重來。
    private var skippedFiles: Set<URL> = []
    private var watchTask: Task<Void, Never>?

    init(isEnabled: Bool) {
        folders = isEnabled ? Self.prepareFolders() : nil
    }

    func reveal() {
        guard let folders else { return }
        NSWorkspace.shared.open(folders.root)
    }

    private static func prepareFolders() -> InboxFolders? {
        guard let folders = InboxFolders.iCloud else { return nil }
        do {
            try folders.createIfNeeded()
            return folders
        } catch {
            return nil
        }
    }

    /// 每 3 秒看一次收件資料夾。檔案要連續兩次大小一樣才算同步完，所以新檔案大約 3 到 6 秒後開始轉。
    func startWatching(for app: AppModel) {
        self.app = app
        guard folders != nil else { return }
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.poll()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func poll() {
        guard let folders else { return }
        let ready = scanner.readyFiles(in: folders.inbox)
        queue = ready.filter { !skippedFiles.contains($0) && $0 != currentFile }
        startNextFileIfIdle()
    }

    /// 手機來的音檔收到就自動轉，用目前的模式、語言、講者與潤飾設定。
    /// 正在轉錄或正在聽某一句時不打斷，等下一輪再看。
    private func startNextFileIfIdle() {
        guard let app, !app.isRunning, !app.isLive, !app.playback.isPlaying, let next = queue.first else { return }
        queue.removeFirst()
        app.setInput(next, fromInbox: true)
        currentFile = next
        app.start()
    }

    /// 轉錄結束後呼叫。成功就把音檔移到「已處理」並回傳新位置；不是手機來的檔案時什麼都不做。
    func finishCurrentFile(succeeded: Bool) throws -> URL? {
        guard let file = currentFile else { return nil }
        currentFile = nil
        guard succeeded, let folders else {
            skippedFiles.insert(file)
            return nil
        }
        do {
            return try folders.markProcessed(file)
        } catch {
            skippedFiles.insert(file)
            throw error
        }
    }
}
