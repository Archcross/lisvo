import Foundation

/// 僅傳入本機路徑。每段一行 JSON，結束時釋放 MLX 權重及 GPU 記憶體。
struct QwenWorker: Sendable {
    struct Chunk: Codable, Sendable {
        let start: Double
        let end: Double
        let text: String
    }

    static func executable() throws -> URL {
        let fm = FileManager.default
        if let url = Bundle.main.resourceURL?.appendingPathComponent("LisvoQwen/LisvoQwen"),
           fm.isExecutableFile(atPath: url.path) { return url }
        // swift build 的命令列工具不在 App 內，限於原始碼建置環境。
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath(),
           executable.lastPathComponent == "transcriber-cli" {
            var build = executable.deletingLastPathComponent()
            for _ in 0..<3 where build.lastPathComponent != ".build" {
                build.deleteLastPathComponent()
            }
            guard build.lastPathComponent == ".build" else { throw QwenError.missingWorker }
            let cli = build.deletingLastPathComponent()
                .appendingPathComponent("build/helper/LisvoQwen/LisvoQwen")
            if fm.isExecutableFile(atPath: cli.path) { return cli }
        }
        throw QwenError.missingWorker
    }

    struct Window: Codable, Equatable, Sendable {
        let start: Double
        let end: Double

        var term: String?
        /// 使用者自填的常用詞。只供辨識器參考，是否採用由 VocabularyReview 決定。
        var vocabulary: String?

        init(start: Double, end: Double, term: String? = nil, vocabulary: String? = nil) {
            self.term = term
            self.vocabulary = vocabulary
            self.start = start
            self.end = end
        }

        init(center: Double, duration: Double) {
            start = max(0, min(center - 7, duration - 14))
            end = min(duration, start + 14)
        }
    }

    let model: URL
    let binary: URL

    init(onEvent: @escaping @Sendable (EngineEvent) -> Void) async throws {
        binary = try Self.executable()
        model = try await QwenModel.prepare(onEvent: onEvent)
    }

    /// 一般重聽只傳時間。英文詞複核另附同一份錄音裡的拼法。所有片段共用一次模型載入。
    func recognize(audio: URL, duration: Double, windows: [Window]? = nil,
                          onEvent: @escaping @Sendable (EngineEvent) -> Void) async throws -> [Chunk] {
        let worker = Process()
        worker.executableURL = binary
        let plan = audio.deletingLastPathComponent().appendingPathComponent("review-\(UUID().uuidString).json")
        defer { if windows != nil { try? FileManager.default.removeItem(at: plan) } }
        if let windows {
            guard !windows.isEmpty else { return [] }
            try JSONEncoder().encode(windows).write(to: plan, options: .atomic)
            worker.arguments = [model.path, audio.path, plan.path]
            onEvent(.status("重新辨識 \(windows.count) 段用詞差異"))
        } else {
            worker.arguments = [model.path, audio.path]
            onEvent(.status("Qwen 台灣版辨識中"))
        }
        let pipe = Pipe()
        worker.standardOutput = pipe
        worker.standardError = FileHandle.nullDevice
        worker.standardInput = FileHandle.nullDevice
        try Task.checkCancellation()
        let exit = worker.exitSignal()
        try worker.run()
        return try await withTaskCancellationHandler {
            defer {
                if worker.isRunning { worker.terminate() }
                try? pipe.fileHandleForReading.close()
            }
            var chunks: [Chunk] = []
            for try await line in pipe.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                guard let item = try? JSONDecoder().decode(Chunk.self, from: Data(line.utf8)),
                      item.start >= 0, item.end > item.start, item.end <= duration + 0.001 else { throw QwenError.recognition }
                if let windows {
                    guard chunks.count < windows.count,
                          abs(item.start - windows[chunks.count].start) < 0.001,
                          abs(item.end - windows[chunks.count].end) < 0.001 else { throw QwenError.recognition }
                } else if abs(item.start - (chunks.last?.end ?? 0)) >= 0.001 {
                    throw QwenError.recognition
                }
                let text = TextCleanup.toTraditional(TextCleanup.removingUndecodableBytes(item.text))
                chunks.append(Chunk(start: item.start, end: item.end, text: text))
                if let windows {
                    onEvent(.progress(Double(chunks.count) / Double(windows.count)))
                    continue
                }
                onEvent(.progress(min(1, item.end / duration)))
                if !text.isEmpty {
                    onEvent(.segments([TranscriptSegment(start: item.start, end: item.end, text: text)]))
                }
            }
            for await _ in exit {}
            try Task.checkCancellation()
            guard worker.terminationStatus == 0, let last = chunks.last else { throw QwenError.recognition }
            if let windows {
                guard windows.count == chunks.count else { throw QwenError.recognition }
            } else if abs(last.end - duration) >= 0.001 {
                throw QwenError.recognition
            }
            return chunks
        } onCancel: {
            if worker.isRunning { worker.terminate() }
        }
    }
}
