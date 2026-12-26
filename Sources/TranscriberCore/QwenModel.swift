import CryptoKit
import Foundation

enum QwenError: LocalizedError {
    case language, missingWorker, download, verification, recognition, empty

    var errorDescription: String? {
        switch self {
        case .language: "標準與精確模式支援中文（台灣）。其他語言請使用快速。"
        case .missingWorker: "找不到 Qwen 辨識器，請重新安裝完整的 Lisvo。"
        case .download: "下載 Qwen 模型失敗。請確認網路及可用空間，再試一次。"
        case .verification: "Qwen 模型檔案驗證失敗，請重新下載。"
        case .recognition: "Qwen 辨識中斷，請確認可用記憶體後再試一次。"
        case .empty: "沒有辨識出文字，請確認錄音中有人聲。"
        }
    }
}

/// 固定台灣版模型的版本和檔案雜湊。模型首次使用才下載，辨識器本身不連網。
enum QwenModel {
    static let revision = "46519f6c7513d9846cfeabda237d27286a09d46a"
    static let base = "https://huggingface.co/Maxkuo/Qwen3-ASR-1.7B-zh-TW-mlx-q8/resolve/" + revision
    static let files = [
        ("config.json", "2e74a751548b8ad7d7526d29365ad8144c345d8b412b1152d25dc6698452712f"),
        ("merges.txt", "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"),
        ("quantization_config.json", "964fe0bcf1c9cb41a0a66616e64c2bfcf93bd5581f3abd869b0e72d3dbc66154"),
        ("tokenizer_config.json", "4942d005604266809309cabc9f4e9cb89ce855d59b14681fdc0e1cc62ea26c4c"),
        ("vocab.json", "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
        ("weights.safetensors", "37ce77b05de0d235ea6db04afeb2b53f401352461ff730198b40b9272958cf2f")
    ]

    static var directory: URL {
        ModelLocations.root.appendingPathComponent("Qwen/" + revision, isDirectory: true)
    }

    static func verified(_ file: URL, digest: String) throws -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 4 * 1024 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == digest
    }

    static func prepare(onEvent: @escaping @Sendable (EngineEvent) -> Void) async throws -> URL {
        let fm = FileManager.default
        if Bundle.main.bundleURL.pathExtension != "app",
           let path = ProcessInfo.processInfo.environment["LISVO_QWEN_MODEL"] {
            let local = URL(fileURLWithPath: path, isDirectory: true)
            for (name, digest) in files {
                guard try verified(local.appendingPathComponent(name), digest: digest) else { throw QwenError.verification }
            }
            return local
        }
        let folder = directory
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        onEvent(.status("檢查 Qwen 台灣版模型"))
        var announced = false
        for (name, digest) in files {
            try Task.checkCancellation()
            let target = folder.appendingPathComponent(name)
            if try verified(target, digest: digest) { continue }
            if !announced {
                onEvent(.status("下載 Qwen 台灣版模型（完整模型約 2.2 GB）"))
                announced = true
            }
            let progress = DownloadProgress(onEvent: onEvent)
            let (file, response) = try await URLSession.shared.download(
                from: URL(string: base + "/" + name)!, delegate: progress
            )
            defer { try? fm.removeItem(at: file) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw QwenError.download }
            guard try verified(file, digest: digest) else { throw QwenError.verification }
            if fm.fileExists(atPath: target.path) {
                _ = try fm.replaceItemAt(target, withItemAt: file)
            } else {
                try fm.moveItem(at: file, to: target)
            }
        }
        return folder
    }

    private final class DownloadProgress: NSObject, URLSessionDownloadDelegate {
        let onEvent: @Sendable (EngineEvent) -> Void
        init(onEvent: @escaping @Sendable (EngineEvent) -> Void) { self.onEvent = onEvent }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {}
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite total: Int64) {
            if total > 10_000_000 {
                onEvent(.progress(min(1, Double(totalBytesWritten) / Double(total))))
            }
        }
    }
}
