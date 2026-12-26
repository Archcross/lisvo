import Foundation

enum OverlapWorker {
    static var model: URL? {
        if Bundle.main.executableURL?.lastPathComponent == "transcriber-cli",
           let path = ProcessInfo.processInfo.environment["LISVO_OVERLAP_MODEL"] {
            return URL(fileURLWithPath: path)
        }
        return Bundle.main.url(forResource: "MossFormer2", withExtension: "npz")
    }

    static func recognize(audio: URL, model: URL, status: @Sendable (String) -> Void) async throws
        -> [OverlapRecovery.Window]
    {
        let scores = audio.deletingLastPathComponent().appendingPathComponent("overlap-\(UUID()).bin")
        defer { try? FileManager.default.removeItem(at: scores) }
        status("偵測重疊語音")
        let detector = ModelLocations.diarization.appendingPathComponent("speaker-diarization/Segmentation.mlmodelc")
        try OverlapDetector.detect(audio: audio, modelURL: detector, output: scores)
        let worker = Process()
        worker.executableURL = try QwenWorker.executable()
        worker.arguments = ["--overlap", QwenModel.directory.path, audio.path, scores.path, model.path]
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
            var windows: [OverlapRecovery.Window] = []
            for try await line in pipe.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                let w = try JSONDecoder().decode(OverlapRecovery.Window.self, from: Data(line.utf8))
                guard w.left >= 0, w.right > w.left, let total = w.total, total > windows.count,
                      total == (windows.first?.total ?? total) else { throw QwenError.recognition }
                windows.append(w)
                status("分離並重聽重疊語音（\(windows.count)/\(total)）")
            }
            for await _ in exit {}
            try Task.checkCancellation()
            guard worker.terminationStatus == 0, windows.count == (windows.first?.total ?? 0)
            else { throw QwenError.recognition }
            return windows
        } onCancel: {
            if worker.isRunning { worker.terminate() }
        }
    }
}
