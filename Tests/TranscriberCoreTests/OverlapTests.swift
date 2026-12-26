import Foundation
import Testing
@testable import TranscriberCore

private typealias Window = OverlapRecovery.Window
private typealias Track = OverlapRecovery.Track

private func sample(_ text: String) -> TranscriptSegment {
    let words = text.enumerated().map { index, char in
        TimedWord(text: String(char), start: Double(index) / 5, end: Double(index + 1) / 5)
    }
    return TranscriptSegment(start: 0, end: Double(text.count) / 5, text: text, speaker: "A", words: words)
}

private func overlap(_ ending: String = "好了", trim: String? = nil) -> Window {
    let first = Track(a: 0, b: 1.4, text: "先把車停" + ending, trim: "把車停" + (trim ?? ending))
    let second = Track(a: 0.8, b: 1.6, text: "你等我", trim: "你等我！")
    return Window(left: 0.8, right: 1.2, tracks: [second, first])
}

@Test func overlapRestoresOnlyMissingEndingAndKeepsTiming() {
    let input = sample("先把車停你等我")
    var segments = [input]
    #expect(OverlapRecovery.merge([overlap(), overlap()], into: &segments) == 1)
    #expect(segments[0].text == "先把車停好了，你等我")
    #expect(segments[0].words.map(\.text).joined() == segments[0].text)
    #expect(segments[0].words.map(\.start) == input.words.map(\.start))
    #expect(segments[0].words.map(\.end) == input.words.map(\.end))
    #expect(segments[0].speaker == input.speaker && segments[0].id == input.id)
    #expect(OverlapRecovery.merge([overlap()], into: &segments) == 0)
}

@Test func overlapRejectsUnsupportedCompletions() {
    let input = sample("先把車停你等我")
    for window in [overlap(trim: "路邊"), overlap("好了123"), overlap("好"), overlap("你等我"),
                   Window(left: 0.8, right: 1.2, tracks: []),
                   Window(left: 8, right: 9, tracks: overlap().tracks)] {
        var segments = [input]
        #expect(OverlapRecovery.merge([window], into: &segments) == 0)
        #expect(segments == [input])
    }
}

@Test func overlapRequiresTwoAnchorsAndMatchingWordText() {
    var mismatch = sample("先把車停你等我")
    mismatch.text += "。"
    for input in [mismatch, sample("先把車停換話題"), sample("完全不對你等我")] {
        var segments = [input]
        #expect(OverlapRecovery.merge([overlap()], into: &segments) == 0)
        #expect(segments == [input])
    }
}

@Test func overlapIsOffByDefault() {
    let settings = JobSettings(engine: .precise, language: .zhTW, speakerDetection: true,
                               speakerCount: 2, polish: false, outputDirectory: URL(filePath: "/tmp"))
    #expect(!settings.separateOverlap)
}

private func interruptionFixture() -> (TranscriptSegment, Window) {
    var line = sample("會議結束大家回家")
    line.speaker = "A"
    line.words[4].end += 0.5
    for i in 5..<line.words.count {
        line.words[i].start += 0.5
        line.words[i].end += 0.5
    }
    line.end += 0.5
    let main = Track(a: 0, b: 2, text: line.text, trim: line.text)
    let quiet = Track(a: 0.83, b: 1.31, text: "嗯嗯嗯", trim: "嗯嗯嗯",
                      enhanced: "嗯嗯嗯", confirmation: "嗯嗯嗯")
    return (line, Window(left: 0.8, right: 1.3, tracks: [main, quiet], probability: 0.85))
}

@Test func separatedInterjectionKeepsBothSidesAndUnknownSpeaker() {
    let (input, window) = interruptionFixture()
    var segments = [input]
    #expect(InterjectionRecovery.merge([window, window], into: &segments) == 1)
    #expect(segments.map(\.text) == ["會議結束","嗯嗯嗯","大家回家"])
    #expect(segments.map(\.speaker) == ["A",nil,"A"])
    #expect(segments.allSatisfy { $0.words.map(\.text).joined() == $0.text && $0.end > $0.start })
    #expect(zip(segments, segments.dropFirst()).allSatisfy { $0.end <= $1.start })
    #expect(InterjectionRecovery.merge([window], into: &segments) == 0)
}

@Test func unconfirmedSecondaryVoiceLeavesTranscriptAlone() {
    let (input, window) = interruptionFixture()
    let weak = Track(a: 0.83, b: 1.31, text: "嗯嗯嗯", trim: "嗯嗯嗯", enhanced: "我知道")
    var segments = [input]
    for test in [
        Window(left: 0.8, right: 1.3, tracks: [window.tracks[0], weak], probability: 0.85),
        Window(left: 0.8, right: 1.3, tracks: window.tracks, probability: 0.2),
        Window(left: 0.8, right: 1.3, tracks: [weak], probability: 0.9)
    ] {
        #expect(InterjectionRecovery.merge([test], into: &segments) == 0)
        #expect(segments == [input])
    }
}
