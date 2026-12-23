import AVFoundation
import Foundation
import TranscriberCore

/// 量聲紋認人的準確度，用來決定 VoiceMatcher 的門檻。每個檔案只取前 20 分鐘。
/// 只印相似度，不印檔名、不印也不存聲紋。
/// - 同一人：同一份錄音裡同一位講者的前半與後半互比。
/// - 不同人：同一份錄音裡不同講者互比。
/// - 跨錄音：每位講者和其他錄音裡所有講者互比（沒有標準答案，看分布有沒有分成兩群）。
func runVoices(files: [URL]) async throws {
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("voices-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: work) }
    var speakers: [(file: Int, print: Voiceprint)] = []

    for (index, file) in files.enumerated() {
        let audio = try await AudioNormalizer.normalize(file, into: work)
        let clip = try firstMinutes(20, of: audio.url, in: work)
        let result = try await Diarizer.shared.diarize(audio: clip, speakerCount: nil) { _ in }
        try? FileManager.default.removeItem(at: audio.url)
        let whole = result.voiceprints()
        let middle = (result.turns.last?.end ?? 0) / 2
        let first = result.voiceprints(in: 0..<middle)
        let second = result.voiceprints(in: middle..<Double.infinity)
        let names = whole.keys.sorted()
        for (position, name) in names.enumerated() {
            guard let own = whole[name] else { continue }
            speakers.append((index, own))
            if let a = first[name], let b = second[name] {
                print(String(format: "同一人\t%d\t%.3f\t%.0f\t%.0f", index, a.similarity(to: b), a.seconds, b.seconds))
            }
            for other in names[(position + 1)...] {
                guard let print2 = whole[other] else { continue }
                print(String(format: "不同人\t%d\t%.3f\t%.0f\t%.0f", index, own.similarity(to: print2), own.seconds, print2.seconds))
            }
        }
        fflush(stdout)
    }
    for (position, a) in speakers.enumerated() {
        for (offset, b) in speakers[(position + 1)...].enumerated() where a.file != b.file {
            print(String(format: "跨錄音\t%d-%d\t%.3f\t%.0f\t%.0f", position, position + 1 + offset, a.print.similarity(to: b.print), a.print.seconds, b.print.seconds))
        }
    }
}

private func firstMinutes(_ minutes: Double, of url: URL, in folder: URL) throws -> URL {
    let source = try AVAudioFile(forReading: url)
    let frames = min(source.length, AVAudioFramePosition(minutes * 60 * source.processingFormat.sampleRate))
    let clip = folder.appendingPathComponent("clip.wav")
    let output = try AVAudioFile(forWriting: clip, settings: source.fileFormat.settings)
    while source.framePosition < frames {
        let count = AVAudioFrameCount(min(1_048_576, frames - source.framePosition))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: count) else { break }
        try source.read(into: buffer, frameCount: count)
        try output.write(from: buffer)
    }
    return clip
}
