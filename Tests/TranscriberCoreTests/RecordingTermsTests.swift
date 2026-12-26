import Foundation
import Testing
@testable import TranscriberCore

@Suite struct RecordingTermsTests {
    typealias Clip = QwenWorker.Chunk

    private func cases(_ a: [String], _ b: [String]) -> ([RecordingTerm], [PrecisionAlignment]) {
        let clips = a.enumerated().map { i, text in
            Clip(start: 10 + Double(i)*12, end: 22 + Double(i)*12, text: text)
        }
        let apple = zip(clips, b).map { clip, text in
            [TimedWord(text: text, start: clip.start, end: clip.start+3)]
        }
        let align = zip(clips, apple).map { PrecisionAlignment(chunk: $0, apple: $1) }
        return (RecordingTerm.plan(clips, apple: apple, alignments: align), align)
    }

    @Test func twoAnchoredReplaysKeepTheOriginalTimeRange() throws {
        let q = ["請找June討論", "交給茱恩處理"]
        let (terms, align) = cases(q, ["請找June討論","交給June處理"])
        let term = try #require(terms.first)
        #expect(terms.count == 1)
        #expect(term.windows.allSatisfy { $0.term == "June" })
        let good = term.windows.map { Clip(start:$0.start,end:$0.end,text:"交給 June 處理。") }
        let bad = Clip(start:good[1].start,end:good[1].end,text:"請找 June 處理。")
        var lines = align[1].segments(q[1])
        let original = lines
        #expect(!term.apply([good[0]],to:&lines))
        #expect(!term.apply([good[0],good[0]],to:&lines))
        #expect(!term.apply([good[0],bad],to:&lines))
        #expect(lines == original)
        #expect(term.apply(good,to:&lines))
        #expect(lines[0].text == "交給June處理")
        #expect(lines[0].words.map(\.text).joined() == lines[0].text)
        #expect(lines[0].words[2].start == original[0].words[2].start)
        #expect(lines[0].words[2].end == original[0].words[3].end)
        #expect(lines[0].id == original[0].id)
        #expect(!term.apply(good,to:&lines))
    }

    @Test func noInventedSpellingOrAmbiguousExpansion() {
        #expect(cases(["請找茱恩討論","交給茱恩處理"],["請找June討論","交給June處理"]).0.isEmpty)
        #expect(cases(["請找June討論","交給茱恩處理"],["請找June討論","交給J恩處理"]).0.isEmpty)
        #expect(cases(["請找Robin討論","交給羅賓處理","也找Robine討論"],
                      ["請找Robin討論","交給Robin處理","也找Robin討論"]).0.isEmpty)
        #expect(cases(["請找June討論","交給他們處理"],["請找June討論","交給他們處理"]).0.isEmpty)
        #expect(cases(["請找June討論","交給茱恩處理"],["請找June討論","交給June討論"]).0.isEmpty)
    }

    @Test func partialSpellingNeedsMatchingFullOccurrence() {
        let q = ["請找Claire討論","交給克萊兒處理","邀請克萊兒加入"]
        let a = ["請找Clair討論","交給Clair處理","邀請C兒加入"]
        #expect(cases(q,a).0.map(\.chunk) == [1,2])
        #expect(cases(Array(q.dropFirst()),Array(a.dropFirst())).0.isEmpty)
    }

    @Test func ordinaryRechecksDoNotTransmitAnyTerms() throws {
        let window = QwenWorker.Window(start: 1, end: 7)
        let data = try JSONEncoder().encode(window)
        #expect(!String(decoding:data,as:UTF8.self).contains("term"))
    }

    @Test func acrossCutsRequiresTwoVotesAndBothAnchors() {
        let a = "找到資料，對，然後", b = "資料，然後", c = "資料對然後呢"
        #expect(ReplyRecovery.crossBoundary([a,b,c],left:"資料",right:"然後") == "對")
        #expect(ReplyRecovery.crossBoundary([a,b,b],left:"資料",right:"然後") == nil)
        #expect(ReplyRecovery.crossBoundary([a,b,c],left:"資料",right:"接著") == nil)
        #expect(ReplyRecovery.crossBoundary([a,b],left:"資料",right:"然後") == nil)
        #expect(ReplyRecovery.crossBoundary(["討論OK那我","討論ok那我",""],left:"討論",right:"那我") == "OK")
    }

    @Test func acrossCutsDoesNotAttributeConsentOrMoveFollowingWord() throws {
        var lines = [TranscriptSegment(start:1,end:1.5,text:"資料。",speaker:"A",words:[TimedWord(text:"資料。",start:1,end:1.5)]),
                     TranscriptSegment(start:2,end:3,text:"然後",speaker:"B",words:[TimedWord(text:"然後",start:2,end:3)])]
        let input = lines
        let reply = ReplyRecovery.Reading(index:0,total:1,text:"",context:"",across:["資料對然後","資料對然後",""])
        #expect(ReplyRecovery.merge([reply],gaps:ReplyRecovery.plan(lines),into:&lines) == 0)
        let gaps = ReplyRecovery.plan(lines,boundaries:[2])
        #expect(ReplyRecovery.merge([reply],gaps:gaps,into:&lines) == 1)
        #expect(lines.map(\.speaker) == ["A",nil,"B"])
        #expect(lines[0] == input[0] && lines[2] == input[1])
        #expect(lines[1].start == 1.5 && lines[1].end == 2)
    }

    @Test func localSpellingLeavesWordTimesAndLexicalUsesIntact() {
        let text = "哦，計劃有變哦。吟哦，哦哦。"
        let words = text.enumerated().map { TimedWord(text:String($1),start:Double($0),end:Double($0+1)) }
        var lines = [TranscriptSegment(start:0,end:Double(words.count),text:text,words:words)]
        TaiwanTranscriptSpelling.apply(to:&lines)
        #expect(lines[0].text == "喔，計畫有變喔。吟哦，哦哦。")
        #expect(lines[0].words.map(\.start) == words.map(\.start))
        #expect(lines[0].words.map(\.text).joined() == lines[0].text)
    }
}
