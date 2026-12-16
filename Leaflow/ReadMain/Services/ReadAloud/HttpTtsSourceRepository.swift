import Foundation
import Combine

@MainActor
final class HttpTtsSourceRepository: ObservableObject {
    static let shared = HttpTtsSourceRepository()

    private let database: AppDatabase
    private let runtimeStore: HttpTtsRuntimeStore
    private let audioCache: HttpTtsAudioCache
    @Published private(set) var sources: [HttpTts]

    init(
        database: AppDatabase = .shared,
        runtimeStore: HttpTtsRuntimeStore = .shared,
        audioCache: HttpTtsAudioCache = .shared
    ) {
        self.database = database
        self.runtimeStore = runtimeStore
        self.audioCache = audioCache
        self.sources = Self.merging(database.fetchAllHttpTts(), into: [])
        LegadoHostEntityStore.updateHttpTtsSources(sources)
    }

    func source(id: Int64) -> HttpTts? {
        sources.first { $0.numericId == id }
    }

    @discardableResult
    func importSources(from json: String) -> Int {
        guard let data = json.data(using: .utf8) else { return 0 }
        let imported: [HttpTts]
        if let array = try? JSONDecoder().decode([HttpTts].self, from: data) {
            imported = array
        } else if let source = try? JSONDecoder().decode(HttpTts.self, from: data) {
            imported = [source]
        } else {
            return 0
        }

        let replacedIDs = imported.compactMap { source in
            sources.first(where: { $0.name == source.name })?.numericId
                ?? sources.first(where: { $0.numericId == source.numericId })?.numericId
        }
        sources = Self.merging(imported, into: sources)
        for sourceID in replacedIDs {
            audioCache.remove(sourceID: sourceID)
        }
        persist()
        return imported.count
    }

    func add(_ source: HttpTts) throws {
        guard !sources.contains(where: { $0.numericId == source.numericId }) else {
            throw HttpTtsSourceRepositoryError.duplicateID(source.numericId)
        }
        guard !sources.contains(where: { $0.name == source.name }) else {
            throw HttpTtsSourceRepositoryError.duplicateName(source.name)
        }
        sources.append(source)
        persist()
    }

    func update(id: Int64, with source: HttpTts) throws {
        guard let index = sources.firstIndex(where: { $0.numericId == id }) else {
            throw HttpTtsSourceRepositoryError.notFound(id)
        }
        guard !sources.enumerated().contains(where: { $0.offset != index && $0.element.name == source.name }) else {
            throw HttpTtsSourceRepositoryError.duplicateName(source.name)
        }
        var replacement = source
        replacement.numericId = id
        sources[index] = replacement
        audioCache.remove(sourceID: id)
        persist()
    }

    func delete(id: Int64) {
        sources.removeAll { $0.numericId == id }
        runtimeStore.clearAll(sourceID: id)
        audioCache.remove(sourceID: id)
        persist()
    }

    func deleteAll() {
        for source in sources {
            runtimeStore.clearAll(sourceID: source.numericId)
            audioCache.remove(sourceID: source.numericId)
        }
        sources.removeAll()
        persist()
    }

    func reload() {
        sources = Self.merging(database.fetchAllHttpTts(), into: [])
        LegadoHostEntityStore.updateHttpTtsSources(sources)
    }

    private func persist() {
        LegadoHostEntityStore.updateHttpTtsSources(sources)
        do {
            try database.replaceAllHttpTts(sources)
        } catch {
            Logger.error(error, context: "保存朗读源")
        }
    }

    private static func merging(_ incoming: [HttpTts], into existing: [HttpTts]) -> [HttpTts] {
        var result = existing
        for source in incoming {
            if let index = result.firstIndex(where: { $0.name == source.name }) {
                var replacement = source
                replacement.numericId = result[index].numericId
                result[index] = replacement
            } else if let index = result.firstIndex(where: { $0.numericId == source.numericId }) {
                result[index] = source
            } else {
                result.append(source)
            }
        }
        return result
    }
}

nonisolated enum HttpTtsSourceRepositoryError: LocalizedError {
    case duplicateName(String)
    case duplicateID(Int64)
    case notFound(Int64)

    var errorDescription: String? {
        switch self {
        case .duplicateName(let name):
            "朗读源“\(name)”已存在"
        case .duplicateID:
            "朗读源 ID 已存在"
        case .notFound:
            "朗读源不存在"
        }
    }
}
