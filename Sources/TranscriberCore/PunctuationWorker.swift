import Foundation

protocol PunctuationPredictor: Sendable {
    /// 為每一段單一講者 token 序列預測 6 類標點機率：[unk, _, ，, 。, ？, 、]。
    func predict(_ turns: [[String]], status: @Sendable (String) -> Void) async throws -> [[[Double]]]
}

/// 透過 LisvoQwen --punct 離線執行 CT-Transformer 標點預測，結束即釋放記憶體。
struct PunctuationWorker: PunctuationPredictor {
    private struct Plan: Encodable {
        let turns: [[String]]
    }

    private struct Row: Decodable {
        let index: Int
        let probs: [[Double]]
    }

    let modelDirectory: URL?

    init(modelDirectory: URL? = nil) {
        self.modelDirectory = modelDirectory
    }

    func predict(_ turns: [[String]], status: @Sendable (String) -> Void) async throws -> [[[Double]]] {
        guard !turns.isEmpty else { return [] }
        let binary = try QwenWorker.executable()
        let model: URL
        if let modelDirectory {
            model = modelDirectory
        } else {
            model = try await PunctuationModel.prepare(status: status)
        }

        let planURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lisvo-punct-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: planURL) }
        try JSONEncoder().encode(Plan(turns: turns)).write(to: planURL, options: .atomic)

        status("優化標點與斷句")
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--punct", model.path, planURL.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try Task.checkCancellation()
        // 必須在 run() 前建立 exitSignal()，避免在 async 工作裡漏收結束通知。
        let exit = process.exitSignal()
        try process.run()
        return try await withTaskCancellationHandler {
            defer {
                if process.isRunning { process.terminate() }
                try? pipe.fileHandleForReading.close()
            }
            var result = Array(repeating: [[Double]](), count: turns.count)
            var received = 0
            for try await line in pipe.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                let row = try JSONDecoder().decode(Row.self, from: Data(line.utf8))
                guard row.index == received, turns.indices.contains(row.index),
                      row.probs.count == turns[row.index].count,
                      row.probs.allSatisfy({ $0.count == 6 })
                else { throw PunctuationError.inference }
                result[row.index] = row.probs
                received += 1
            }
            for await _ in exit {}
            try Task.checkCancellation()
            guard process.terminationStatus == 0, received == turns.count else {
                throw PunctuationError.inference
            }
            return result
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}
