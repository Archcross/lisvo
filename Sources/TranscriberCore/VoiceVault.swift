import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// 記住的一份聲紋：誰、什麼時候記的。同一個人可以有好幾份（不同場合、不同麥克風）。
public struct VoiceRecord: Codable, Sendable, Equatable {
    public let name: String
    public let voiceprint: Voiceprint
    public let date: Date

    public init(name: String, voiceprint: Voiceprint, date: Date = Date()) {
        self.name = name
        self.voiceprint = voiceprint
        self.date = date
    }
}

public enum VoiceVaultError: LocalizedError, Equatable {
    case unavailable
    case cannotOpen
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .unavailable: "這台 Mac 沒有可用的安全晶片，或沒有設定登入密碼，不能儲存聲紋。"
        case .cannotOpen: "聲紋檔解不開。它可能來自另一台 Mac，或這台 Mac 曾經重置。"
        case .cancelled: "沒有通過驗證，聲紋沒有讀取。"
        }
    }
}

/// 上鎖與開鎖用的金鑰。正式版在安全晶片裡，測試用一般金鑰。
public protocol VoiceVaultKey: Sendable {
    /// 存進檔案、下次用來找回金鑰的資料。安全晶片的版本是晶片加密過的，只有同一台 Mac 的晶片認得。
    var stored: Data { get }
    /// 只能上鎖，不能開鎖，所以新增聲紋不必驗證。
    var publicKey: P256.KeyAgreement.PublicKey { get }
    /// 驗證使用者後，回傳開鎖用的函式。
    func unlock(reason: String) async throws -> @Sendable (_ sealed: Data, _ encapsulated: Data) throws -> Data
}

/// 安全晶片（Secure Enclave）裡的金鑰。金鑰拿不出晶片，檔案複製到別台電腦也解不開。
/// 開鎖前要通過 Touch ID；沒有指紋可用時（例如闔上螢幕）改用這台 Mac 的登入密碼。
public struct EnclaveKey: VoiceVaultKey {
    private typealias PrivateKey = SecureEnclave.P256.KeyAgreement.PrivateKey

    /// 存進檔案的兩把鑰匙，都由晶片加密過。
    private struct Stored: Codable {
        /// 開聲紋用的，每次使用都要驗證身分。
        let vault: Data
        /// 只用來確認「這是不是同一台 Mac」，不必驗證，也解不開聲紋。
        /// 系統還原金鑰時不檢查來源，要實際用過才知道晶片認不認得。
        let probe: Data
    }

    public let stored: Data
    public let publicKey: P256.KeyAgreement.PublicKey
    private let vaultKey: Data

    /// - Parameter stored: 之前存的金鑰資料；nil 代表產生新的。
    public init(stored: Data?) throws {
        guard SecureEnclave.isAvailable else { throw VoiceVaultError.unavailable }
        if let stored {
            do {
                let keys = try JSONDecoder().decode(Stored.self, from: stored)
                let probe = try PrivateKey(dataRepresentation: keys.probe)
                _ = try probe.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PrivateKey().publicKey)
                publicKey = try PrivateKey(dataRepresentation: keys.vault).publicKey
                vaultKey = keys.vault
                self.stored = stored
            } catch {
                throw VoiceVaultError.cannotOpen
            }
        } else {
            do {
                let key = try PrivateKey(accessControl: Self.accessControl())
                publicKey = key.publicKey
                vaultKey = key.dataRepresentation
                self.stored = try JSONEncoder().encode(Stored(vault: vaultKey, probe: PrivateKey().dataRepresentation))
            } catch {
                throw VoiceVaultError.unavailable
            }
        }
    }

    private static func accessControl() throws -> SecAccessControl {
        guard let control = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], nil
        ) else { throw VoiceVaultError.unavailable }
        return control
    }

    public func unlock(reason: String) async throws -> @Sendable (Data, Data) throws -> Data {
        // 每次讀取都用新的 LAContext，上一次的驗證不會沿用到下一次。
        let context = LAContext()
        do {
            guard try await context.evaluateAccessControl(
                try Self.accessControl(), operation: .useKeyKeyExchange, localizedReason: reason
            ) else { throw VoiceVaultError.cancelled }
        } catch {
            throw VoiceVaultError.cancelled
        }
        guard let key = try? PrivateKey(dataRepresentation: vaultKey, authenticationContext: context) else { throw VoiceVaultError.cannotOpen }
        return { try VoiceVault.open($0, encapsulated: $1, with: key) }
    }
}

/// 加密的聲紋庫，只存在這台 Mac，不經過 iCloud。
///
/// 每份聲紋（含人名）各自加密成一筆（HPKE：P-256、AES-256-GCM）。檔案裡看得到的只有筆數。
/// - 新增：只用公開金鑰上鎖，不必驗證。
/// - 讀取、刪除某個人：要通過 Touch ID 或登入密碼。
/// 防的是檔案外流（複製、備份、雲端同步）。
public struct VoiceVault: Sendable {
    struct Sealed: Codable {
        let encapsulated: Data
        let data: Data
    }

    private struct File: Codable {
        var version = 1
        let key: Data
        var records: [Sealed]
    }

    static let ciphersuite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256
    static let info = Data("Lisvo voice vault v1".utf8)

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lisvo/Voices/voices.json")
    }

    public let url: URL
    private let makeKey: @Sendable (Data?) throws -> any VoiceVaultKey

    public init(
        url: URL = VoiceVault.defaultURL,
        makeKey: @escaping @Sendable (Data?) throws -> any VoiceVaultKey = { try EnclaveKey(stored: $0) }
    ) {
        self.url = url
        self.makeKey = makeKey
    }

    /// 有沒有記住任何聲紋。不必解密。
    public var isEmpty: Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        // 檔案在但讀不懂時當作有東西，讓使用者看到錯誤，不要默默略過。
        return (try? load())?.records.isEmpty ?? false
    }

    /// 加一份聲紋，不必驗證。檔案解不開（來自別台 Mac）時丟出錯誤，不會蓋掉它。
    public func add(_ record: VoiceRecord) throws {
        let existing = try load()
        let key = try makeKey(existing?.key)
        var file = existing ?? File(key: key.stored, records: [])
        file.records.append(try Self.seal(record, to: key.publicKey))
        try save(file)
    }

    /// 讀出全部聲紋，會要求驗證。
    public func records(reason: String) async throws -> [VoiceRecord] {
        guard let file = try load(), !file.records.isEmpty else { return [] }
        return try await decrypt(file, reason: reason)
    }

    /// 刪掉某個人的所有聲紋，會要求驗證。回傳剩下的。
    @discardableResult
    public func remove(name: String, reason: String) async throws -> [VoiceRecord] {
        guard var file = try load() else { return [] }
        let records = try await decrypt(file, reason: reason)
        // 驗證期間可能又加了新的，重讀一次；新的只會接在後面，前面的順序不變。
        let added = (try load())?.records.dropFirst(file.records.count) ?? []
        file.records = zip(file.records, records).filter { $0.1.name != name }.map(\.0) + added
        if file.records.isEmpty { try removeAll() } else { try save(file) }
        return records.filter { $0.name != name }
    }

    /// 全部刪除，包含金鑰資料。不必驗證，解不開的檔案也能清掉。
    public func removeAll() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    // MARK: - 加解密

    static func seal(_ record: VoiceRecord, to publicKey: P256.KeyAgreement.PublicKey) throws -> Sealed {
        var sender = try HPKE.Sender(recipientKey: publicKey, ciphersuite: ciphersuite, info: info)
        let data = try sender.seal(JSONEncoder().encode(record))
        return Sealed(encapsulated: sender.encapsulatedKey, data: data)
    }

    static func open(_ data: Data, encapsulated: Data, with key: some HPKEDiffieHellmanPrivateKey) throws -> Data {
        var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: ciphersuite, info: info, encapsulatedKey: encapsulated)
        return try recipient.open(data)
    }

    private func decrypt(_ file: File, reason: String) async throws -> [VoiceRecord] {
        let open = try await makeKey(file.key).unlock(reason: reason)
        do {
            return try file.records.map {
                try JSONDecoder().decode(VoiceRecord.self, from: open($0.data, $0.encapsulated))
            }
        } catch {
            throw VoiceVaultError.cannotOpen
        }
    }

    private func load() throws -> File? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { throw VoiceVaultError.cannotOpen }
        return file
    }

    private func save(_ file: File) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(file).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
