import Foundation

extension Process {
    /// 執行前呼叫，之後以 `for await _ in` 等程式結束。
    /// 不用 waitUntilExit：它靠執行緒的 run loop 收結束通知，在 async 工作裡可能收不到而一直等下去。
    /// 工作取消時會提早返回，讀 terminationStatus 前要先檢查取消。
    func exitSignal() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        terminationHandler = { _ in continuation.finish() }
        return stream
    }
}
