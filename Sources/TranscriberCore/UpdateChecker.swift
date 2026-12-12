import Foundation

/// 語意化版本（major.minor.patch），用來比較目前 App 版本與 GitHub Releases 最新版本。
public struct SemanticVersion: Comparable, Sendable, Equatable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// 接受 `v0.1.2`、`0.1.2`、`1.2` 或帶有 `-beta` / `+build` 後綴的標籤字串。
    public init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        // 比對主版本號時忽略先行版本（-beta）與建置中繼資料（+123）。
        if let suffixIndex = trimmed.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            trimmed = String(trimmed[..<suffixIndex])
        }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard
            let major = Int(parts[0]), major >= 0,
            let minor = Int(parts[1]), minor >= 0
        else { return nil }
        let patch: Int
        if parts.count == 3 {
            guard let parsedPatch = Int(parts[2]), parsedPatch >= 0 else { return nil }
            patch = parsedPatch
        } else {
            patch = 0
        }
        self.init(major: major, minor: minor, patch: patch)
    }

    public var description: String {
        "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

/// 從 GitHub Releases API 取回的發佈版本資訊。
public struct ReleaseInfo: Sendable, Equatable, Identifiable {
    public var id: String { tagName }
    public let version: SemanticVersion
    public let tagName: String
    public let name: String
    public let notes: String
    public let releaseURL: URL
    public let downloadURL: URL?
    public let publishedAt: Date?

    public init(
        version: SemanticVersion,
        tagName: String,
        name: String,
        notes: String,
        releaseURL: URL,
        downloadURL: URL?,
        publishedAt: Date?
    ) {
        self.version = version
        self.tagName = tagName
        self.name = name
        self.notes = notes
        self.releaseURL = releaseURL
        self.downloadURL = downloadURL
        self.publishedAt = publishedAt
    }
}

public enum UpdateCheckResult: Sendable, Equatable {
    case upToDate(current: SemanticVersion, latest: SemanticVersion)
    case updateAvailable(current: SemanticVersion, release: ReleaseInfo)
}

public enum UpdateCheckError: LocalizedError, Sendable, Equatable {
    case invalidCurrentVersion(String)
    case invalidReleaseData
    case rateLimited
    case notFound
    case httpStatus(Int)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .invalidCurrentVersion(let raw):
            "無法辨識目前的版本號「\(raw)」。"
        case .invalidReleaseData:
            "收到的版本資訊格式無法辨識。"
        case .rateLimited:
            "向 GitHub 查詢更新的次數太頻繁，請稍後再試。"
        case .notFound:
            "在 GitHub 找不到公開發佈的版本。"
        case .httpStatus(let code):
            "檢查更新失敗（伺服器回應代碼 \(code)）。"
        case .network(let message):
            "無法連線檢查更新：\(message)"
        }
    }
}

/// 向 GitHub Releases 查詢最新公開版本，供 App 提醒使用者下載更新。
public struct UpdateChecker: Sendable {
    public static let defaultLatestReleaseAPI = URL(string: "https://api.github.com/repos/Archcross/lisvo/releases/latest")!
    public static let defaultReleasesPage = URL(string: "https://github.com/Archcross/lisvo/releases/latest")!

    public typealias DataFetcher = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public let endpoint: URL
    private let fetch: DataFetcher

    public init(
        endpoint: URL = defaultLatestReleaseAPI,
        fetch: @escaping DataFetcher = { try await URLSession.shared.data(for: $0) }
    ) {
        self.endpoint = endpoint
        self.fetch = fetch
    }

    public func check(currentVersion: String) async throws -> UpdateCheckResult {
        guard let current = SemanticVersion(currentVersion) else {
            throw UpdateCheckError.invalidCurrentVersion(currentVersion)
        }

        var request = URLRequest(url: endpoint)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Lisvo/\(current)", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await fetch(request)
        } catch let error as UpdateCheckError {
            throw error
        } catch {
            throw UpdateCheckError.network(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse {
            switch http.statusCode {
            case 200:
                break
            case 403, 429:
                throw UpdateCheckError.rateLimited
            case 404:
                throw UpdateCheckError.notFound
            default:
                throw UpdateCheckError.httpStatus(http.statusCode)
            }
        }

        let release = try Self.parseRelease(from: data)
        if release.version > current {
            return .updateAvailable(current: current, release: release)
        }
        return .upToDate(current: current, latest: release.version)
    }

    public static func parseRelease(from data: Data) throws -> ReleaseInfo {
        let payload: GitHubReleasePayload
        do {
            payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        } catch {
            throw UpdateCheckError.invalidReleaseData
        }

        guard
            let version = SemanticVersion(payload.tagName),
            let releaseURL = URL(string: payload.htmlUrl)
        else {
            throw UpdateCheckError.invalidReleaseData
        }

        let downloadURL = payload.assets?
            .first(where: { $0.name.lowercased().hasSuffix(".zip") })
            .flatMap { URL(string: $0.browserDownloadUrl) }

        let publishedAt: Date?
        if let rawDate = payload.publishedAt {
            publishedAt = parseISO8601Date(rawDate)
        } else {
            publishedAt = nil
        }

        let displayName = (payload.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = (payload.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        return ReleaseInfo(
            version: version,
            tagName: payload.tagName,
            name: displayName.isEmpty ? payload.tagName : displayName,
            notes: notes,
            releaseURL: releaseURL,
            downloadURL: downloadURL,
            publishedAt: publishedAt
        )
    }

    private static func parseISO8601Date(_ raw: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: raw) { return date }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: raw)
    }
}

private struct GitHubReleasePayload: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadUrl: String

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadUrl = "browser_download_url"
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let htmlUrl: String
    let publishedAt: String?
    let assets: [Asset]?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlUrl = "html_url"
        case publishedAt = "published_at"
        case assets
    }
}
