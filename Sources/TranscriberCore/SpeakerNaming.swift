import Foundation

extension Transcript {
    /// 出現過的講者，照第一次開口的順序。
    public var speakers: [String] {
        var seen: Set<String> = []
        return segments.compactMap(\.speaker).filter { seen.insert($0).inserted }
    }

    /// 整份逐字稿的講者改名，潤飾版一起改。改成已有的名字等於把兩位講者合併。
    public func renamingSpeakers(_ names: [String: String]) -> Transcript {
        func rename(_ speaker: String?) -> String? { speaker.map { names[$0] ?? $0 } }
        var copy = self
        for index in copy.segments.indices { copy.segments[index].speaker = rename(copy.segments[index].speaker) }
        if var polished = copy.polished {
            for index in polished.indices { polished[index].speaker = rename(polished[index].speaker) }
            copy.polished = polished
        }
        return copy
    }
}

/// 拿這次的講者和記住的聲紋比對，判斷是誰。
public enum VoiceMatcher {
    public struct Match: Sendable, Equatable {
        public let name: String
        public let similarity: Double
        /// true：夠像，直接標名字。false：只提示「可能是」，由使用者確認。
        public let isCertain: Bool
    }

    /// 門檻由 `transcriber-cli --voices` 量實際錄音決定，見 README「認出講者」。
    static let certain = 0.75
    static let possible = 0.67
    /// 第一名要比第二名（另一個人）高出這麼多，才算確定。
    static let margin = 0.1
    /// 說話少於這個秒數，聲紋不穩，不比對也不記。
    public static let minimumSeconds = 10.0

    public static func match(_ speakers: [String: Voiceprint], with records: [VoiceRecord]) -> [String: Match] {
        speakers.compactMapValues { voiceprint in
            guard voiceprint.seconds >= minimumSeconds else { return nil }
            // 同一個人有好幾份聲紋時，取最像的那份：不同麥克風的聲紋差很多，平均反而不像任何一份。
            var best: [String: Double] = [:]
            for record in records {
                best[record.name] = max(best[record.name] ?? -1, voiceprint.similarity(to: record.voiceprint))
            }
            let ranked = best.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            guard let top = ranked.first, top.value >= possible else { return nil }
            let runnerUp = ranked.dropFirst().first?.value ?? -1
            return Match(name: top.key, similarity: top.value, isCertain: top.value >= certain && top.value - runnerUp >= margin)
        }
    }
}
