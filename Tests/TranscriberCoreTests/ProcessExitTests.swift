import Foundation
import Testing
@testable import TranscriberCore

@Suite struct ProcessExitTests {
    private func shell(_ script: String) -> (Process, Pipe) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        let pipe = Pipe()
        process.standardOutput = pipe
        return (process, pipe)
    }

    /// 讀完輸出後才等結束，反覆執行都要能返回並拿到結束碼。
    @Test(.timeLimit(.minutes(1))) func alwaysReturns() async throws {
        for i in 0..<200 {
            let (process, pipe) = shell("echo a; exit \(i % 3)")
            let exit = process.exitSignal()
            try process.run()
            for try await _ in pipe.fileHandleForReading.bytes.lines { await Task.yield() }
            for await _ in exit {}
            #expect(process.terminationStatus == Int32(i % 3))
        }
    }

    @Test(.timeLimit(.minutes(1))) func cancellationStopsWaiting() async throws {
        let (process, _) = shell("exec sleep 50")
        let exit = process.exitSignal()
        try process.run()
        defer { process.terminate() }
        let waiting = Task { for await _ in exit {}; return Task.isCancelled }
        waiting.cancel()
        #expect(await waiting.value)
    }
}
