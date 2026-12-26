import Foundation

enum ReplyWorker {
    static func recognize(_ gaps: [ReplyRecovery.Gap], audio: URL, status: @Sendable (String) -> Void)
        async throws -> [ReplyRecovery.Reading]
    {
        guard !gaps.isEmpty else { return [] }
        let plan = audio.deletingLastPathComponent().appendingPathComponent("replies-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: plan) }
        try JSONEncoder().encode(gaps).write(to: plan, options: .atomic)
        status("尋找交談中的短回應")
        let process = Process()
        process.executableURL = try QwenWorker.executable()
        process.arguments = ["--replies", QwenModel.directory.path, audio.path, plan.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try Task.checkCancellation()
        let exit = process.exitSignal()
        try process.run()
        return try await withTaskCancellationHandler {
            defer {
                if process.isRunning { process.terminate() }
                try? pipe.fileHandleForReading.close()
            }
            var values: [ReplyRecovery.Reading] = []
            for try await line in pipe.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                let row = try JSONDecoder().decode(ReplyRecovery.Reading.self, from: Data(line.utf8))
                guard gaps.indices.contains(row.index), row.index > (values.last?.index ?? -1),
                      row.total <= gaps.count, row.total > values.count, row.total == (values.first?.total ?? row.total)
                else { throw QwenError.recognition }
                values.append(ReplyRecovery.Reading(index: row.index, total: row.total,
                    text: TextCleanup.toTraditional(row.text), context: TextCleanup.toTraditional(row.context), extended: row.extended,
                    across: row.across?.map { TextCleanup.toTraditional($0) },
                    bridge: row.bridge?.map { TextCleanup.toTraditional($0) }))
                if values.count == 1 || values.count % 5 == 0 || values.count == row.total {
                    status("重聽短回應（\(values.count)/\(row.total)）")
                }
            }
            for await _ in exit {}
            try Task.checkCancellation()
            guard process.terminationStatus == 0, values.count == (values.first?.total ?? 0)
            else { throw QwenError.recognition }
            return values
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}
