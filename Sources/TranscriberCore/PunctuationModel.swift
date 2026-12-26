import CryptoKit
import Foundation

enum PunctuationError: LocalizedError {
    case download, verification, inference

    var errorDescription: String? {
        switch self {
        case .download: "下載標點模型失敗，已保留原標點。"
        case .verification: "標點模型檔案驗證失敗，已保留原標點。"
        case .inference: "標點優化中斷，已保留原標點。"
        }
    }
}

/// FunASR CT-Transformer 中英口語標點恢復模型（Apache 2.0）。
/// 首次在繁中精確模式使用時才下載並驗證雜湊，推論全程離線。
enum PunctuationModel {
    static let revision = "432aeba669265e7aeb06b9359753419683b38597"
    static let base = "https://huggingface.co/csukuangfj/sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12/resolve/" + revision
    static let files = [
        ("model.onnx", "e93593a6dbd69a07f8734ef269dbe861a379755f8d1c8354719432116f2c44bd"),
        ("tokens.json", "c960ab87bccea4aa15cf49a59f71973c2c330b46668048cd8da253749ec71ee3"),
    ]

    static var directory: URL {
        ModelLocations.punctuation.appendingPathComponent(revision, isDirectory: true)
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

    static func prepare(status: @Sendable (String) -> Void) async throws -> URL {
        let fm = FileManager.default
        if Bundle.main.bundleURL.pathExtension != "app",
           let path = ProcessInfo.processInfo.environment["LISVO_PUNC_MODEL"] {
            let local = URL(fileURLWithPath: path, isDirectory: true)
            for (name, digest) in files {
                guard try verified(local.appendingPathComponent(name), digest: digest) else {
                    throw PunctuationError.verification
                }
            }
            return local
        }
        let folder = directory
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var announced = false
        for (name, digest) in files {
            try Task.checkCancellation()
            let target = folder.appendingPathComponent(name)
            if try verified(target, digest: digest) { continue }
            if !announced {
                status("下載標點模型（約 285 MB）")
                announced = true
            }
            let (file, response) = try await URLSession.shared.download(from: URL(string: base + "/" + name)!)
            defer { try? fm.removeItem(at: file) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PunctuationError.download }
            guard try verified(file, digest: digest) else { throw PunctuationError.verification }
            if fm.fileExists(atPath: target.path) {
                _ = try fm.replaceItemAt(target, withItemAt: file)
            } else {
                try fm.moveItem(at: file, to: target)
            }
        }
        return folder
    }
}
