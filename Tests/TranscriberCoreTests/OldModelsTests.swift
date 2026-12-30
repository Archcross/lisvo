import Foundation
import Testing
@testable import TranscriberCore

@Suite struct OldModelsTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("OldModels-\(UUID().uuidString)")
    private var folder: URL { root.appendingPathComponent("Whisper") }

    private func write(_ path: String) throws {
        let file = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 10_000).write(to: file)
    }

    private func writeModel() throws {
        try write("models/argmaxinc/whisperkit-coreml/openai_whisper/weights.bin")
        try write("models/argmaxinc/whisperkit-coreml/.cache/huggingface/file.metadata")
        try write("whisper-model-location.txt")
    }

    @Test func nothingToCleanWithoutOldModels() throws {
        #expect(OldModels(folder: folder).size() == nil)
        try OldModels(folder: folder).remove()
    }

    @Test func removesTheWholeFolderAndLeavesOtherModels() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try writeModel()
        let other = root.appendingPathComponent("Qwen/weights")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let models = OldModels(folder: folder)
        #expect(try #require(models.size()) >= 30_000)
        try models.remove()
        #expect(models.size() == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test func keepsFilesItDoesNotRecognize() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try writeModel()
        try write("models/mine/notes.txt")
        let models = OldModels(folder: folder)
        try models.remove()
        #expect(models.size() == nil)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("models/mine/notes.txt").path))
    }

    @Test func ignoresAFolderThatIsALink() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try writeModel()
        let link = root.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let models = OldModels(folder: link)
        #expect(models.size() == nil)
        try models.remove()
        #expect(OldModels(folder: folder).size() != nil)
    }
}
