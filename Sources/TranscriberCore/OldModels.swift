import Foundation

/// 舊版 Lisvo 下載、現在用不到的模型。0.2 起改用 Qwen，Whisper 模型（約 1.5 GB）不會再被讀取。
/// 只認得舊版自己寫進去的項目，資料夾裡有別的檔案就留著。
public struct OldModels: Sendable {
    let folder: URL

    public init() {
        self.init(folder: ModelLocations.root.appendingPathComponent("Whisper", isDirectory: true))
    }

    init(folder: URL) {
        self.folder = folder
    }

    /// 舊版寫入的項目。下載暫存（.cache）也在 whisperkit-coreml 裡面。
    private var items: [URL] {
        [
            folder.appendingPathComponent("models/argmaxinc/whisperkit-coreml", isDirectory: true),
            folder.appendingPathComponent("whisper-model-location.txt"),
        ]
    }

    /// 佔用的空間；沒有舊模型時是 nil。
    public func size() -> Int64? {
        let manager = FileManager.default
        guard isRealFolder else { return nil }
        let found = items.filter { manager.fileExists(atPath: $0.path) }
        guard !found.isEmpty else { return nil }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        var total: Int64 = 0
        for item in found {
            let files = manager.enumerator(at: item, includingPropertiesForKeys: Array(keys))
            for case let file as URL in files ?? .init() {
                total += Self.allocatedSize(of: file, keys: keys)
            }
            total += Self.allocatedSize(of: item, keys: keys)
        }
        return total
    }

    /// 刪除舊模型，再收掉空資料夾。刪了不能復原，呼叫前要先讓使用者確認。
    public func remove() throws {
        let manager = FileManager.default
        guard isRealFolder else { return }
        for item in items where manager.fileExists(atPath: item.path) {
            try manager.removeItem(at: item)
        }
        for path in ["models/argmaxinc", "models", ""] {
            let parent = path.isEmpty ? folder : folder.appendingPathComponent(path, isDirectory: true)
            let rest = (try? manager.contentsOfDirectory(atPath: parent.path)) ?? ["?"]
            guard rest.allSatisfy({ $0 == ".DS_Store" }) else { break }
            try manager.removeItem(at: parent)
        }
    }

    /// 使用者把資料夾換成捷徑（符號連結）指到別處時不處理，免得刪到別的地方。
    private var isRealFolder: Bool {
        ["", "models", "models/argmaxinc"].allSatisfy { path in
            let url = path.isEmpty ? folder : folder.appendingPathComponent(path)
            let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            return type != .typeSymbolicLink
        }
    }

    private static func allocatedSize(of file: URL, keys: Set<URLResourceKey>) -> Int64 {
        guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { return 0 }
        return Int64(values.totalFileAllocatedSize ?? 0)
    }
}
