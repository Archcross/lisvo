import Foundation
import TranscriberCore

/// 轉錄完成後的操作：修改逐字稿、講者改名與辨認。
extension AppModel {
    // MARK: - 修改逐字稿

    struct SegmentDraft: Equatable {
        let id: UUID
        var text: String
        var issue: String?
    }

    struct TermSuggestion: Equatable {
        let id: UUID
        var term: String
        var issue: String?
    }

    /// 轉錄全部完成、檔案都存好後才能修改。即時字幕存檔後不保留檔案紀錄，所以不提供。
    var canCorrect: Bool { finishedResult != nil && !isRunning && !isLive && correction == nil }

    var isEditingText: Bool { correction != nil || isTypingTerm }

    func beginCorrection(_ segment: TranscriptSegment) {
        guard canCorrect else { return }
        termSuggestion = nil
        correction = SegmentDraft(id: segment.id, text: segment.text)
        play(segment)
    }

    func saveCorrection() {
        guard let draft = correction, var result = finishedResult,
              let old = result.transcript.segments.first(where: { $0.id == draft.id }) else { return }
        let text = SegmentCorrection.clean(draft.text)
        guard !text.isEmpty else {
            correction?.issue = "內容不能是空的。"
            return
        }
        guard text != old.text else {
            correction = nil
            return
        }
        let skipped: [String]
        do {
            skipped = try result.correctSegment(draft.id, to: text)
        } catch {
            // 前幾個檔案可能已寫入，保留它們的摘要，讓使用者可以接著重試。
            finishedResult = result
            correction?.issue = "沒有全部存好：\(error.localizedDescription) 請再按一次存檔。"
            return
        }
        guard skipped.count < result.files.count else {
            correction?.issue = "逐字稿檔案已修改或移走，沒有存檔。"
            return
        }
        finishedResult = result
        segments = result.transcript.segments
        correction = nil
        stageText = "已存檔"
        if !skipped.isEmpty { showNotice("檔案已修改或移走，未更新：\(skipped.joined(separator: "、"))") }
        if let term = SegmentCorrection.suggestedTerm(from: old.text, to: text),
           !Vocabulary(vocabularyText).terms.contains(term) {
            termSuggestion = TermSuggestion(id: draft.id, term: term)
        }
    }

    func addSuggestedTerm() {
        guard let suggestion = termSuggestion else { return }
        let term = suggestion.term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let updated = Vocabulary.adding(term, to: vocabularyText) else {
            termSuggestion?.issue = "請填 2 到 20 個字的中文或英文詞。"
            return
        }
        vocabularyText = updated
        termSuggestion = nil
        stageText = "已把「\(term)」加入我的詞庫"
    }

    // MARK: - 講者

    /// 轉好的逐字稿裡的講者；沒有分講者或還沒轉完時是空的。
    var speakers: [String] { finishedResult?.transcript.speakers ?? [] }

    /// 記住過聲音，而且還有沒取名、聲紋夠用的講者時，才需要讀聲紋。
    var canIdentify: Bool {
        !vaultIsEmpty && speakers.contains { Self.isUnnamed($0) && canRemember($0) }
    }

    static func isUnnamed(_ speaker: String) -> Bool { speaker.hasPrefix("講者 ") }

    static func cleanName(_ name: String) -> String {
        name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    func canRemember(_ speaker: String) -> Bool {
        (finishedResult?.voiceprints[speaker]?.seconds ?? 0) >= VoiceMatcher.minimumSeconds
    }

    func refreshVault() { vaultIsEmpty = vault.isEmpty }

    func clearSpeakers() {
        finishedResult = nil
        correction = nil
        termSuggestion = nil
        speakerSaveIssue = nil
        speakerSuggestions = [:]
    }

    /// 讀聲紋比對這次的講者，這時才要求驗證身分。逐字稿已經存好，取消或沒人在也不影響。
    func identifySpeakers() {
        guard canIdentify, !isIdentifying, let result = finishedResult else { return }
        isIdentifying = true
        Task {
            defer { isIdentifying = false }
            do {
                let records = try await vault.records(reason: "比對這次的講者是誰")
                // 驗證期間可能已經開始處理別的檔案。
                guard finishedResult?.outputFolder == result.outputFolder else { return }
                let unnamed = (finishedResult?.voiceprints ?? [:]).filter { Self.isUnnamed($0.key) }
                let matches = VoiceMatcher.match(unnamed, with: records)
                let certain = matches.filter(\.value.isCertain).mapValues(\.name)
                speakerSuggestions = matches.filter { !$0.value.isCertain }.mapValues(\.name)
                guard applyNames(certain) else { return }
                if !certain.isEmpty {
                    showNotice("已認出：\(Set(certain.values).sorted().joined(separator: "、"))")
                } else if matches.isEmpty {
                    showNotice("沒有認出記住的人")
                }
            } catch VoiceVaultError.cancelled {
                // 使用者取消，按鈕還在，不用再提示。
            } catch {
                showNotice(error.localizedDescription)
            }
        }
    }

    func renameSpeaker(_ speaker: String, to newName: String, remember: Bool) -> Bool {
        let name = Self.cleanName(newName)
        guard !name.isEmpty, speakers.contains(speaker) else { return false }
        let voiceprint = finishedResult?.voiceprints[speaker]
        guard applyNames([speaker: name]) else { return false }
        if remember, let voiceprint {
            do {
                try vault.add(VoiceRecord(name: name, voiceprint: voiceprint))
                refreshVault()
                showNotice("已記住\(name)的聲音")
            } catch {
                showNotice("聲音沒有記住：\(error.localizedDescription)")
            }
        }
        return true
    }

    /// 逐檔確認儲存結果後，才更新畫面和聲紋對應。
    private func applyNames(_ names: [String: String]) -> Bool {
        guard !names.isEmpty else { return true }
        guard var result = finishedResult else { return false }
        let changes = names.filter { $0.key != $0.value }
        let skipped: [String]
        do {
            skipped = try result.renameSpeakers(changes)
        } catch {
            // 前幾個檔案可能已寫入，保留它們的摘要，讓使用者可以接著重試。
            finishedResult = result
            stageText = "講者尚未全部儲存"
            speakerSaveIssue = "\(error.localizedDescription) 請再按一次儲存。"
            return false
        }
        let savedCount = result.files.count - skipped.count
        stageText = "講者已儲存（\(savedCount)/\(result.files.count)）"
        speakerSaveIssue = skipped.isEmpty ? nil : "檔案已修改或移走，未更新：\(skipped.joined(separator: "、"))"
        guard savedCount > 0 else {
            stageText = "講者未儲存"
            return false
        }
        for (from, to) in changes {
            speakerSuggestions[from] = nil
            guard let moved = result.voiceprints.removeValue(forKey: from) else { continue }
            // 兩位講者合併成同一人時，聲紋也合併。
            let other = result.voiceprints[to]
            result.voiceprints[to] = other.flatMap {
                Voiceprint(averaging: [$0.vector, moved.vector], seconds: $0.seconds + moved.seconds)
            } ?? moved
        }
        finishedResult = result
        segments = result.transcript.segments
        return true
    }

    func showNotice(_ text: String) {
        if !notices.contains(text) { notices.append(text) }
    }
}
