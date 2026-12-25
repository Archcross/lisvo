import CryptoKit
import Foundation
import LocalAuthentication
import Testing
@testable import TranscriberCore

/// 測試用的一般金鑰，記錄要求驗證幾次。正式版的安全晶片金鑰需要真人驗證，不能在單元測試裡跑。
private final class SoftwareKeys: @unchecked Sendable {
    var unlocks = 0
    var isApproved = true

    struct Key: VoiceVaultKey {
        let key: P256.KeyAgreement.PrivateKey
        let owner: SoftwareKeys
        var stored: Data { key.rawRepresentation }
        var publicKey: P256.KeyAgreement.PublicKey { key.publicKey }
        func unlock(reason: String) async throws -> @Sendable (Data, Data) throws -> Data {
            owner.unlocks += 1
            guard owner.isApproved else { throw VoiceVaultError.cancelled }
            let key = key
            return { try VoiceVault.open($0, encapsulated: $1, with: key) }
        }
    }

    func make(_ stored: Data?) throws -> any VoiceVaultKey {
        Key(key: try stored.map { try .init(rawRepresentation: $0) } ?? .init(), owner: self)
    }
}

private func voice(_ values: [Float], seconds: Double = 60) -> Voiceprint {
    Voiceprint(averaging: [values], seconds: seconds)!
}

@Suite struct VoiceVaultTests {
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent("vault-\(UUID().uuidString)/voices.json")
    private let keys = SoftwareKeys()
    private var vault: VoiceVault { VoiceVault(url: url, makeKey: { [keys] in try keys.make($0) }) }
    private func cleanUp() { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    @Test func addingNeedsNoUnlockAndFileHidesNames() async throws {
        defer { cleanUp() }
        #expect(vault.isEmpty)
        try vault.add(VoiceRecord(name: "王小明", voiceprint: voice([1, 0])))
        try vault.add(VoiceRecord(name: "Amy", voiceprint: voice([0, 1])))
        #expect(!vault.isEmpty)
        #expect(keys.unlocks == 0)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("王小明") && !text.contains("Amy") && !text.contains("vector"))

        #expect(try await vault.records(reason: "").map(\.name) == ["王小明", "Amy"])
        #expect(keys.unlocks == 1)
    }

    @Test func refusesToReadWithoutApproval() async throws {
        defer { cleanUp() }
        try vault.add(VoiceRecord(name: "王小明", voiceprint: voice([1, 0])))
        keys.isApproved = false
        await #expect(throws: VoiceVaultError.cancelled) { try await vault.records(reason: "") }
        await #expect(throws: VoiceVaultError.cancelled) { try await vault.remove(name: "王小明", reason: "") }
        #expect(!vault.isEmpty)
    }

    @Test func removesOnePersonAndDeletesFileWhenEmpty() async throws {
        defer { cleanUp() }
        for name in ["甲", "乙", "甲"] { try vault.add(VoiceRecord(name: name, voiceprint: voice([1, 0]))) }
        #expect(try await vault.remove(name: "甲", reason: "").map(\.name) == ["乙"])
        #expect(try await vault.records(reason: "").map(\.name) == ["乙"])
        try await vault.remove(name: "乙", reason: "")
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func fileFromAnotherMacIsNeitherReadNorOverwritten() async throws {
        defer { cleanUp() }
        try vault.add(VoiceRecord(name: "王小明", voiceprint: voice([1, 0])))
        let before = try Data(contentsOf: url)
        // 另一台 Mac 的晶片認不得這把金鑰。
        let other = VoiceVault(url: url, makeKey: { stored in
            guard stored == nil else { throw VoiceVaultError.cannotOpen }
            return try SoftwareKeys().make(nil)
        })
        await #expect(throws: VoiceVaultError.cannotOpen) { try await other.records(reason: "") }
        #expect(throws: VoiceVaultError.cannotOpen) { try other.add(VoiceRecord(name: "乙", voiceprint: voice([0, 1]))) }
        #expect(try Data(contentsOf: url) == before)
    }

    /// 真的安全晶片：能產生金鑰與上鎖，但認不得不是它產生的金鑰。
    @Test(.enabled(if: SecureEnclave.isAvailable)) func enclaveKeySealsAndRejectsForeignKeys() throws {
        let key = try EnclaveKey(stored: nil)
        #expect(try EnclaveKey(stored: key.stored).publicKey.rawRepresentation == key.publicKey.rawRepresentation)
        _ = try VoiceVault.seal(VoiceRecord(name: "甲", voiceprint: voice([1, 0])), to: key.publicKey)
        // 晶片加密過的檢查鑰匙只要變了，就等於不是這顆晶片產生的。
        var keys = try JSONDecoder().decode([String: Data].self, from: key.stored)
        for index in keys["probe"]!.indices { keys["probe"]![index] ^= 0xFF }
        let foreign = try JSONEncoder().encode(keys)
        #expect(throws: VoiceVaultError.cannotOpen) { try EnclaveKey(stored: foreign) }
        // 沒有經過驗證，不能用開聲紋的鑰匙。
        let context = LAContext()
        context.interactionNotAllowed = true
        let locked = try SecureEnclave.P256.KeyAgreement.PrivateKey(
            dataRepresentation: try #require(keys["vault"]), authenticationContext: context)
        #expect(throws: (any Error).self) {
            try locked.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PrivateKey().publicKey)
        }
    }
}

@Suite struct VoiceMatcherTests {
    /// 和 [1, 0] 的相似度剛好是 value 的聲紋。
    private func voiceprint(similarity value: Float, seconds: Double = 60) -> Voiceprint {
        voice([value, (1 - value * value).squareRoot()], seconds: seconds)
    }
    private let ming = VoiceRecord(name: "小明", voiceprint: voice([1, 0]))

    @Test func namesCertainSuggestsPossibleIgnoresOthers() {
        let matches = VoiceMatcher.match([
            "講者 1": voiceprint(similarity: 0.85),
            "講者 2": voiceprint(similarity: 0.7),
            "講者 3": voiceprint(similarity: 0.6),
            "講者 4": voiceprint(similarity: 0.95, seconds: 5),
        ], with: [ming])
        #expect(matches["講者 1"]?.isCertain == true)
        #expect(matches["講者 2"]?.isCertain == false)
        #expect(matches["講者 3"] == nil)
        #expect(matches["講者 4"] == nil)
    }

    @Test func onlySuggestsWhenTwoPeopleAreClose() {
        let similar = VoiceRecord(name: "小華", voiceprint: voiceprint(similarity: 0.98))
        #expect(VoiceMatcher.match(["講者 1": voice([1, 0])], with: [ming, similar])["講者 1"]?.isCertain == false)
        // 同一個人有兩份很像的聲紋，不算互相競爭。
        let sameName = VoiceRecord(name: "小明", voiceprint: voiceprint(similarity: 0.98))
        #expect(VoiceMatcher.match(["講者 1": voice([1, 0])], with: [ming, sameName])["講者 1"]?.isCertain == true)
    }

    @Test func voiceprintIgnoresUnusableVectors() {
        #expect(Voiceprint(averaging: [], seconds: 1) == nil)
        #expect(Voiceprint(averaging: [[0, 0]], seconds: 1) == nil)
        #expect(Voiceprint(averaging: [[.nan, 1], [3, 0]], seconds: 1)?.vector == [1, 0])
    }
}

@Suite struct SpeakerNamingTests {
    private let transcript = Transcript(
        sourceFileName: "a.m4a", engine: .fast, language: .zhTW, detectedLanguage: nil,
        audioDuration: 3, processingSeconds: 1, speakerDetection: true,
        segments: [
            TranscriptSegment(start: 0, end: 1, text: "早", speaker: "講者 1"),
            TranscriptSegment(start: 1, end: 2, text: "你好", speaker: "講者 2"),
            TranscriptSegment(start: 2, end: 3, text: "嗯"),
        ],
        polished: [PolishedParagraph(start: 0, end: 1, speaker: "講者 1", original: "早", polished: "早。", didPolish: true)]
    )

    @Test func renamesEverywhereAndCanMerge() {
        let renamed = transcript.renamingSpeakers(["講者 1": "小明"])
        #expect(renamed.segments.map(\.speaker) == ["小明", "講者 2", nil])
        #expect(renamed.polished?.first?.speaker == "小明")
        #expect(renamed.renamingSpeakers(["講者 2": "小明"]).speakers == ["小明"])
        // 兩位互換名字不會混在一起。
        #expect(transcript.renamingSpeakers(["講者 1": "講者 2", "講者 2": "講者 1"]).speakers == ["講者 2", "講者 1"])
    }

    @Test func updatesExportsButKeepsFilesTheUserEdited() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("naming-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try Exporter.write(transcript, baseName: "會議", to: folder)
        let edited = folder.appendingPathComponent("會議.txt")
        try "我改過的內容".write(to: edited, atomically: true, encoding: .utf8)

        let renamed = transcript.renamingSpeakers(["講者 1": "小明"])
        #expect(try Exporter.update(from: transcript, to: renamed, baseName: "會議", in: folder) == ["會議.txt"])
        #expect(try String(contentsOf: edited, encoding: .utf8) == "我改過的內容")
        for name in ["會議_時間軸.txt", "會議.srt", "會議_潤飾.txt", "會議.json"] {
            let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            #expect(text.contains("小明") && !text.contains("講者 1"))
        }
        // 第二次改名仍然能更新。
        let again = renamed.renamingSpeakers(["小明": "王小明"])
        #expect(try Exporter.update(from: renamed, to: again, baseName: "會議", in: folder) == ["會議.txt"])
    }

    @Test func savingSameNameRetriesRestoredFileAndProtectsEdits() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("restore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var result = try PipelineResult(saving: transcript, to: folder)
        let edited = result.files[0]
        let moved = result.files[1]
        let backup = moved.appendingPathExtension("bak")
        try "我改過的內容".write(to: edited, atomically: true, encoding: .utf8)
        try FileManager.default.moveItem(at: moved, to: backup)
        #expect(try result.renameSpeakers(["講者 1": "小明"]) == [edited.lastPathComponent, moved.lastPathComponent])
        #expect(!FileManager.default.fileExists(atPath: moved.path))
        try FileManager.default.moveItem(at: backup, to: moved)
        #expect(try result.renameSpeakers([:]) == [edited.lastPathComponent])
        #expect(try String(contentsOf: moved, encoding: .utf8).contains("小明"))
        #expect(try String(contentsOf: edited, encoding: .utf8) == "我改過的內容")
    }

    @Test func retryAfterPartialSaveKeepsLastSuccessfulVersionOfEachFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("retry-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var result = try PipelineResult(saving: transcript, to: folder)
        let blocked = result.files[1]
        let backup = blocked.appendingPathExtension("bak")
        try FileManager.default.moveItem(at: blocked, to: backup)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try result.renameSpeakers(["講者 1": "小明"]) }
        #expect(result.transcript.speakers.first == "講者 1")
        #expect(try String(contentsOf: result.files[0], encoding: .utf8).contains("小明"))
        try FileManager.default.removeItem(at: blocked)
        try FileManager.default.moveItem(at: backup, to: blocked)
        #expect(try result.renameSpeakers(["講者 1": "王先生"]).isEmpty)
        for url in result.files {
            #expect(try String(contentsOf: url, encoding: .utf8).contains("王先生"))
        }
    }

    @Test func missingFolderDoesNotCommitRename() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString)")
        var result = try PipelineResult(saving: transcript, to: folder)
        try FileManager.default.removeItem(at: folder)
        #expect(try result.renameSpeakers(["講者 1": "小明"]).count == result.files.count)
        #expect(result.transcript.speakers.first == "講者 1")
    }

    @Test func renameAfterRecognitionUpdatesAllFinalFiles() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("rename-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        var original = transcript
        original.polished = nil
        var result = try await TranscriptionPipeline.saveThenRefine(
            original, originalName: "錄音", outputDirectory: base, started: Date(),
            polish: { input in
                input.segments.map {
                    PolishedParagraph(start: $0.start, end: $0.end, speaker: $0.speaker,
                                      original: $0.text, polished: $0.text + "。", didPolish: true)
                }
            }, name: { _, _ in ("週會", nil) }, onEvent: { _ in }
        )
        #expect(result.files.count == 7)
        for (speaker, name) in [("講者 1", "小明"), ("講者 2", "小芳"), ("小芳", "王小芳")] {
            #expect(try result.renameSpeakers([speaker: name]).isEmpty)
            for file in result.files {
                let text = try String(contentsOf: file, encoding: .utf8)
                #expect(text.contains("小明") && text.contains(name), "\(file.lastPathComponent)")
            }
        }
        let current = result.transcript
        #expect(current.segments.map(\.speaker) == ["小明", "王小芳", nil])
        #expect(current.polished?.map(\.speaker) == current.segments.map(\.speaker))
        #expect(current.segments.map(\.id) == original.segments.map(\.id))
    }
}
