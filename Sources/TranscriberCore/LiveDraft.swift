import Foundation

/// 即時字幕的草稿：邊說邊寫進本機檔案，App 當機或被強制結束時，下次打開可以救回。
/// 正常停止、逐字稿存好之後就刪掉。
///
/// 檔案每行一筆 JSON，只往後加，不改寫前面的內容；寫到一半中斷時最多壞掉最後一行。
/// 使用期間鎖住檔案，程式結束時系統自動解鎖，所以「鎖得到」就代表上次沒有正常收尾。
public final class LiveDraft {
    enum Record: Codable, Equatable {
        case started(date: Date, language: TranscriptionLanguage, source: String, translation: String?)
        case segment(TranscriptSegment)
        /// 還沒定案的文字，text 會整段取代前一筆。中文常常一分鐘才定案一次，只存定案會少掉最後一大段。
        case volatile(text: String, elapsed: Double)
        case translation(original: String, translated: String)
    }

    /// 暫定文字每秒更新好幾次，最快每隔幾秒寫一次。
    static let volatileInterval: TimeInterval = 2

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lisvo/Drafts", isDirectory: true)
    }

    public let url: URL
    private let file: LockedFile
    private let startedAt: Date
    private var lastVolatile: Date?

    public init(
        in directory: URL = LiveDraft.defaultDirectory,
        startedAt: Date,
        language: TranscriptionLanguage,
        source: String,
        translation: TranslationTarget?
    ) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("live-\(UUID().uuidString).jsonl")
        guard let file = LockedFile(url, create: true) else { throw CocoaError(.fileWriteUnknown) }
        self.file = file
        self.startedAt = startedAt
        try write(.started(date: startedAt, language: language, source: source, translation: translation?.rawValue))
    }

    public func append(_ segment: TranscriptSegment) throws {
        try write(.segment(segment))
        // 定案後，下一段暫定文字馬上可以寫。
        lastVolatile = nil
    }

    public func updateVolatile(_ text: String, now: Date = Date()) throws {
        guard !text.isEmpty else { return }
        if let lastVolatile, now.timeIntervalSince(lastVolatile) < Self.volatileInterval { return }
        lastVolatile = now
        try write(.volatile(text: text, elapsed: now.timeIntervalSince(startedAt)))
    }

    public func appendTranslation(of original: String, _ translated: String) throws {
        try write(.translation(original: original, translated: translated))
    }

    /// 逐字稿已經存好，草稿用不到了。
    public func discard() {
        try? FileManager.default.removeItem(at: url)
    }

    private func write(_ record: Record) throws {
        var data = try JSONEncoder().encode(record)
        data.append(0x0A)
        try file.handle.write(contentsOf: data)
    }

    // MARK: - 救回

    /// 上次沒有正常收尾的一場字幕。持有期間鎖住草稿，另一個 Lisvo 不會重複救回。
    public struct Recovered {
        public let startedAt: Date
        public let language: TranscriptionLanguage
        public let source: String
        public let translation: TranslationTarget?
        public let segments: [TranscriptSegment]
        public let translations: [String: String]
        let url: URL
        let file: LockedFile

        /// 逐字稿存好之後才呼叫；存檔失敗就留著，下次再救。
        public func discard() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 找出可以救回的草稿，由舊到新。正在使用中的跳過；沒有任何文字的直接刪掉。
    public static func recoverable(in directory: URL = LiveDraft.defaultDirectory) -> [Recovered] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix("live-") && $0.pathExtension == "jsonl" }
            .compactMap(recover)
            .sorted { $0.startedAt < $1.startedAt }
    }

    private static func recover(_ url: URL) -> Recovered? {
        guard let file = LockedFile(url, create: false), let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        // 讀不懂的行（多半是寫到一半的最後一行）跳過，其他照樣救。
        let records = data.split(separator: 0x0A).compactMap { try? decoder.decode(Record.self, from: Data($0)) }
        guard case .started(let date, let language, let source, let translation)? = records.first else { return nil }

        var segments: [TranscriptSegment] = []
        var translations: [String: String] = [:]
        var pending: (text: String, elapsed: Double)?
        for record in records.dropFirst() {
            switch record {
            case .started: break
            case .segment(let segment):
                segments.append(segment)
                pending = nil
            case .volatile(let text, let elapsed): pending = (text, elapsed)
            case .translation(let original, let translated): translations[original] = translated
            }
        }
        if let pending {
            let start = segments.last?.end ?? 0
            segments.append(TranscriptSegment(start: start, end: max(start, pending.elapsed), text: pending.text))
        }
        guard !segments.isEmpty else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return Recovered(
            startedAt: date, language: language, source: source,
            translation: translation.flatMap(TranslationTarget.init(rawValue:)),
            segments: segments, translations: translations, url: url, file: file
        )
    }
}

/// 開著期間獨占的檔案。已經被別人（含同一個程式的另一處）鎖住時建立失敗。
final class LockedFile {
    let handle: FileHandle

    init?(_ url: URL, create: Bool) {
        let descriptor = open(url.path, O_RDWR | O_APPEND | O_CLOEXEC | (create ? O_CREAT | O_EXCL : 0), 0o600)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }
}
