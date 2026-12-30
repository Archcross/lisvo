import AppKit
import Foundation
import Observation
import TranscriberCore

enum UpdateDialogState: Identifiable, Equatable {
    case available(current: SemanticVersion, release: ReleaseInfo)
    case upToDate(version: String)
    case failed(String)

    var id: String {
        switch self {
        case .available(_, let release): "available-\(release.tagName)"
        case .upToDate(let version): "upToDate-\(version)"
        case .failed(let message): "failed-\(message)"
        }
    }
}

/// 檢查 GitHub 上有沒有新版。和轉錄、字幕互不相干。
@MainActor
@Observable
final class UpdateModel {
    var checksAutomatically: Bool {
        didSet { UserDefaults.standard.set(checksAutomatically, forKey: Keys.automatic) }
    }
    private(set) var available: ReleaseInfo?
    private(set) var isChecking = false
    var dialog: UpdateDialogState?
    private var checkTask: Task<Void, Never>?

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    private enum Keys {
        static let automatic = "autoCheckUpdates"
        static let skippedVersion = "skippedUpdateVersion"
    }

    /// - Parameter automaticByDefault: 使用者沒設定過時，啟動後要不要自動檢查。
    init(automaticByDefault: Bool) {
        checksAutomatically = UserDefaults.standard.object(forKey: Keys.automatic) as? Bool ?? automaticByDefault
        if checksAutomatically {
            checkTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.check(manual: false)
            }
        }
    }

    func check(manual: Bool) {
        guard !isChecking else { return }
        if manual {
            checkTask?.cancel()
        }
        isChecking = true
        checkTask = Task {
            defer { isChecking = false }
            do {
                let result = try await UpdateChecker().check(currentVersion: Self.currentVersion)
                guard !Task.isCancelled else { return }
                switch result {
                case .updateAvailable(let current, let release):
                    let skipped = UserDefaults.standard.string(forKey: Keys.skippedVersion)
                    if !manual, skipped == release.version.description { return }
                    available = release
                    if manual {
                        dialog = .available(current: current, release: release)
                    }
                case .upToDate:
                    available = nil
                    if manual {
                        dialog = .upToDate(version: Self.currentVersion)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                if manual {
                    dialog = .failed(error.localizedDescription)
                }
            }
        }
    }

    func showDetails() {
        guard let release = available else { return }
        let current = SemanticVersion(Self.currentVersion) ?? SemanticVersion(major: 0, minor: 0, patch: 0)
        dialog = .available(current: current, release: release)
    }

    func openReleasePage(_ url: URL = UpdateChecker.defaultReleasesPage) {
        NSWorkspace.shared.open(url)
    }

    func skip(_ release: ReleaseInfo) {
        UserDefaults.standard.set(release.version.description, forKey: Keys.skippedVersion)
        available = nil
        dialog = nil
    }

    func dismissBanner() {
        available = nil
    }
}
