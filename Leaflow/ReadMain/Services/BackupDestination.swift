import Foundation
import Combine

// MARK: - WebDAV 配置

/// 一个 WebDAV 网盘配置项
nonisolated struct WebDAVConfig: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    /// 展示名称（如「坚果云」）
    var name: String
    /// 服务器地址（WebDAV 根，如 https://dav.jianguoyun.com/dav/）
    var url: String
    var username: String
    /// 注意：按产品决定以明文存储于 UserDefaults
    var password: String
    /// 备份存放的子目录（相对 url，默认 "qireader"）
    var directory: String

    init(
        id: UUID = UUID(),
        name: String = "",
        url: String = "",
        username: String = "",
        password: String = "",
        directory: String = "qireader"
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.username = username
        self.password = password
        self.directory = directory
    }

    /// 备份数据树在远端的根目录 URL：<url>/<directory>/
    var remoteRootURL: URL? {
        guard var base = URL(string: url.trimmingCharacters(in: .whitespaces)) else { return nil }
        // 规范化：确保以目录形式结尾
        let dir = directory.trimmingCharacters(in: CharacterSet(charactersIn: " /"))
        if !dir.isEmpty {
            base = base.appendingPathComponent(dir, isDirectory: true)
        }
        return base
    }

    var displayName: String {
        name.isEmpty ? (URL(string: url)?.host ?? "WebDAV") : name
    }
}

// MARK: - 备份目的地

/// 当前激活的备份目的地
enum BackupDestination: Hashable, Sendable {
    case iCloud
    case webdav(UUID)
}

// MARK: - 目的地存储

/// 管理可用的备份目的地（内置 iCloud + 用户添加的 WebDAV），以及当前激活项
@MainActor
final class BackupDestinationStore: ObservableObject {
    static let shared = BackupDestinationStore()

    private static let activeKey = "BackupActiveDestination"
    private let database = AppDatabase.shared

    @Published private(set) var webDAVConfigs: [WebDAVConfig]
    @Published private(set) var active: BackupDestination

    private init() {
        // 载入 WebDAV 配置（来自 AppDatabase.app_blobs，告别 UserDefaults 大对象）
        let loadedConfigs: [WebDAVConfig]
        if let data = AppDatabase.shared.getBlob(key: AppDatabase.BlobKey.backupWebDAVConfigs),
           let decoded = try? JSONDecoder().decode([WebDAVConfig].self, from: data) {
            loadedConfigs = decoded
        } else {
            loadedConfigs = []
        }
        webDAVConfigs = loadedConfigs

        // 载入激活目的地
        let raw = UserDefaults.standard.string(forKey: Self.activeKey) ?? "icloud"
        if raw.hasPrefix("webdav:"),
           let uuid = UUID(uuidString: String(raw.dropFirst("webdav:".count))),
           loadedConfigs.contains(where: { $0.id == uuid }) {
            active = .webdav(uuid)
        } else {
            active = .iCloud
        }
    }

    // MARK: - 查询

    func config(for id: UUID) -> WebDAVConfig? {
        webDAVConfigs.first { $0.id == id }
    }

    /// 当前激活的 WebDAV 配置（激活项为 iCloud 时返回 nil）
    var activeWebDAVConfig: WebDAVConfig? {
        if case let .webdav(id) = active {
            return config(for: id)
        }
        return nil
    }

    /// 当前激活目的地的展示名
    var activeDisplayName: String {
        switch active {
        case .iCloud:
            return "iCloud 云盘"
        case .webdav(let id):
            return config(for: id)?.displayName ?? "WebDAV"
        }
    }

    // MARK: - 修改

    func setActive(_ destination: BackupDestination) {
        active = destination
        persistActive()
    }

    /// 新增或更新一个 WebDAV 配置（按 id 匹配）
    func upsert(_ config: WebDAVConfig) {
        if let idx = webDAVConfigs.firstIndex(where: { $0.id == config.id }) {
            webDAVConfigs[idx] = config
        } else {
            webDAVConfigs.append(config)
        }
        persistConfigs()
    }

    func remove(_ id: UUID) {
        webDAVConfigs.removeAll { $0.id == id }
        // 若删除的是当前激活项，回退到 iCloud
        if case let .webdav(activeId) = active, activeId == id {
            active = .iCloud
            persistActive()
        }
        persistConfigs()
        // 清理该配置的增量同步状态缓存
        WebDAVClient.clearSyncState(for: id)
    }

    // MARK: - 持久化

    private func persistConfigs() {
        if let data = try? JSONEncoder().encode(webDAVConfigs) {
            try? database.setBlob(key: AppDatabase.BlobKey.backupWebDAVConfigs, data: data)
        }
    }

    private func persistActive() {
        let raw: String
        switch active {
        case .iCloud:
            raw = "icloud"
        case .webdav(let id):
            raw = "webdav:\(id.uuidString)"
        }
        UserDefaults.standard.set(raw, forKey: Self.activeKey)
    }
}
