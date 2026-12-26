import CryptoKit
import Foundation

/// 把逐字稿寫成各種檔案。格式對齊 aTrain 的輸出，另外加上 VTT 與潤飾版。
public enum Exporter {
    /// 給讀稿的人與 AI 的說明。純文字看不出語氣，AI 解讀時容易把玩笑或客套當真。
    public static let notice = """
        這是語音轉出的逐字稿，沒有保留語氣、表情和現場情況，也可能有錯字。
        請不要只憑文字推斷說話者的態度或情緒。
        遇到可能是玩笑、反話、客套或猶豫的句子，請就該時間軸聆聽原音檔確認。
        """

    /// 文字檔：說明放最前面，空一行再接內容。
    public static func withNotice(_ text: String) -> String { notice + "\n\n" + text }

    public static func write(_ transcript: Transcript, baseName name: String, to folder: URL) throws -> [URL] {
        try save(transcript, baseName: name, to: folder).map(\.url)
    }

    /// 每個檔案分別記下實際寫入內容的摘要。只留在記憶體，部分更新失敗時也能重試。
    struct SavedFile: Sendable {
        let url: URL
        var digest: SHA256.Digest
    }

    static func save(_ transcript: Transcript, baseName name: String, to folder: URL) throws -> [SavedFile] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try render(transcript, baseName: name).map { file in
            let url = folder.appendingPathComponent(file.name)
            try file.data.write(to: url, options: .atomic)
            return SavedFile(url: url, digest: SHA256.hash(data: file.data))
        }
    }

    /// 只有前後兩份逐字稿的呼叫端，沿用舊稿作為比對依據。
    public static func update(from old: Transcript, to new: Transcript, baseName name: String, in folder: URL) throws -> [String] {
        _ = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        var files = try render(old, baseName: name).map {
            SavedFile(url: folder.appendingPathComponent($0.name), digest: SHA256.hash(data: $0.data))
        }
        return try update(new, baseName: name, files: &files)
    }

    /// 只更新這次轉錄實際寫出的檔案。使用者自己改過或刪掉的檔案不動。
    static func update(_ transcript: Transcript, baseName name: String, files: inout [SavedFile]) throws -> [String] {
        let outputs = try Dictionary(uniqueKeysWithValues: render(transcript, baseName: name).map { ($0.name, $0.data) })
        var skipped: [String] = []
        for index in files.indices {
            let url = files[index].url
            let filename = url.lastPathComponent
            guard let data = outputs[filename] else { throw CocoaError(.fileWriteUnknown) }
            let current: Data
            do {
                current = try Data(contentsOf: url)
            } catch CocoaError.fileReadNoSuchFile {
                skipped.append(filename)
                continue
            }
            if current == data { continue }
            guard SHA256.hash(data: current) == files[index].digest else {
                skipped.append(filename)
                continue
            }
            try data.write(to: url, options: .atomic)
            files[index].digest = SHA256.hash(data: data)
            guard try Data(contentsOf: url) == data else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
        }
        return skipped
    }

    private static func render(_ transcript: Transcript, baseName name: String) throws -> [(name: String, data: Data)] {
        var outputs: [(String, String)] = [
            ("\(name).txt", withNotice(plainText(transcript))),
            ("\(name)_時間軸.txt", withNotice(timestampedText(transcript))),
            ("\(name)_maxqda.txt", withNotice(maxqdaText(transcript))),
            // SRT 沒有註解語法，加說明會變成一句字幕，所以不加。
            ("\(name).srt", srt(transcript)),
            ("\(name).vtt", vtt(transcript)),
        ]
        if transcript.polished != nil {
            outputs.append(("\(name)_潤飾.txt", withNotice(polishedText(transcript))))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try outputs.map { ($0.0, Data($0.1.utf8)) } + [("\(name).json", encoder.encode(TranscriptFile(transcript: transcript)))]
    }

    /// JSON 檔的內容：逐字稿原有欄位，再加一欄 `notice`。
    private struct TranscriptFile: Encodable {
        enum CodingKeys: CodingKey { case notice }
        let transcript: Transcript

        func encode(to encoder: Encoder) throws {
            try transcript.encode(to: encoder)
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(Exporter.notice, forKey: .notice)
        }
    }

    // MARK: - 格式

    /// 依講者分段的純文字，沒有時間。
    static func plainText(_ transcript: Transcript) -> String {
        paragraphs(transcript.segments).map { paragraph in
            let body = paragraph.texts.joined(separator: separator(for: transcript))
            if let speaker = paragraph.speaker, transcript.speakerDetection {
                return "\(speaker)：\(body)"
            }
            return body
        }.joined(separator: "\n\n") + "\n"
    }

    /// 每句一行，前面標開始時間與講者。
    static func timestampedText(_ transcript: Transcript) -> String {
        transcript.segments.map { segment in
            let time = "[\(clock(segment.start))]"
            if transcript.speakerDetection {
                return "\(time) \(segment.speaker ?? "未知講者")：\(segment.text)"
            }
            return "\(time) \(segment.text)"
        }.joined(separator: "\n") + "\n"
    }

    /// 與 aTrain 的 transcription_maxqda.txt 相同排法：講者名稱獨立一行，句子前加 [hh:mm:ss] 時間戳，
    /// MAXQDA 匯入後點時間戳可以跳到對應音訊。
    static func maxqdaText(_ transcript: Transcript) -> String {
        var output = ""
        var currentSpeaker: String?
        for segment in transcript.segments {
            if transcript.speakerDetection {
                let speaker = segment.speaker ?? "未知講者"
                if speaker != currentSpeaker {
                    output += (output.isEmpty ? "" : "\n\n") + speaker + "\n"
                    currentSpeaker = speaker
                }
            }
            output += "[\(clock(segment.start))] - \(segment.text) "
        }
        return output.trimmingCharacters(in: .whitespaces) + "\n"
    }

    static func srt(_ transcript: Transcript) -> String {
        transcript.segments.enumerated().map { index, segment in
            let label = transcript.speakerDetection ? "\(segment.speaker ?? "未知講者")：" : ""
            return "\(index + 1)\n\(clock(segment.start, millisecondSeparator: ",")) --> \(clock(segment.end, millisecondSeparator: ","))\n\(label)\(segment.text)\n"
        }.joined(separator: "\n")
    }

    static func vtt(_ transcript: Transcript) -> String {
        let cues = transcript.segments.map { segment in
            let voice = transcript.speakerDetection ? "<v \(segment.speaker ?? "未知講者")>" : ""
            return "\(clock(segment.start, millisecondSeparator: ".")) --> \(clock(segment.end, millisecondSeparator: "."))\n\(voice)\(segment.text)\n"
        }
        // NOTE 是 VTT 的註解，播放時不會顯示。
        return "WEBVTT\n\nNOTE\n\(notice)\n\n" + cues.joined(separator: "\n")
    }

    static func polishedText(_ transcript: Transcript) -> String {
        guard let polished = transcript.polished else { return "" }
        // 整段只有口頭禪的段落潤飾後是空的，不印。
        return polished.filter { !$0.polished.isEmpty }.map { paragraph in
            let time = "[\(clock(paragraph.start))]"
            if let speaker = paragraph.speaker, transcript.speakerDetection {
                return "\(time) \(speaker)：\(paragraph.polished)"
            }
            return "\(time) \(paragraph.polished)"
        }.joined(separator: "\n\n") + "\n"
    }

    // MARK: - 工具

    struct Paragraph {
        var speaker: String?
        var start: Double
        var end: Double
        var texts: [String]
    }

    /// 同一位講者連續的句子合成一段。
    static func paragraphs(_ segments: [TranscriptSegment]) -> [Paragraph] {
        var result: [Paragraph] = []
        for segment in segments {
            if let last = result.indices.last, result[last].speaker == segment.speaker {
                result[last].texts.append(segment.text)
                result[last].end = segment.end
            } else {
                result.append(Paragraph(speaker: segment.speaker, start: segment.start, end: segment.end, texts: [segment.text]))
            }
        }
        return result
    }

    /// 中日文句子直接相接，其他語言用空白隔開。
    static func separator(for transcript: Transcript) -> String {
        let language = transcript.detectedLanguage ?? transcript.language.languageCode ?? ""
        let cjk = ["zh", "yue", "ja"].contains { language.hasPrefix($0) }
        return cjk ? "" : " "
    }

    /// 秒數轉成 hh:mm:ss；給了毫秒分隔符號時輸出 hh:mm:ss,mmm（SRT）或 hh:mm:ss.mmm（VTT）。
    public static func clock(_ seconds: Double, millisecondSeparator: String? = nil) -> String {
        let safe = max(0, seconds.isFinite ? seconds : 0)
        let totalMilliseconds = Int((safe * 1000).rounded())
        let hours = totalMilliseconds / 3_600_000
        let minutes = (totalMilliseconds / 60_000) % 60
        let secs = (totalMilliseconds / 1000) % 60
        let millis = totalMilliseconds % 1000
        let base = String(format: "%02d:%02d:%02d", hours, minutes, secs)
        guard let millisecondSeparator else { return base }
        return base + millisecondSeparator + String(format: "%03d", millis)
    }
}
