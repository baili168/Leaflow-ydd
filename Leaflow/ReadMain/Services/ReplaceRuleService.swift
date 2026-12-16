import Foundation
import SwiftUI
import Combine

@MainActor
class ReplaceRuleService: ObservableObject {
    static let shared = ReplaceRuleService()

    private let database: AppDatabase

    @Published var rules: [ReplaceRule] = []
    @Published var isLoading = false

    /// 规则版本号，每次增删改操作后自增，供外部检测规则是否变化
    @Published private(set) var rulesVersion: Int = 0

    @Published private var cachedEnabledRulesJson: String?

    init(database: AppDatabase = .shared) {
        self.database = database
        loadRules()
    }

    // MARK: - SQLite 存储与 JVM appDb.replaceRuleDao 同步

    private func loadRules() {
        self.rules = database.fetchAllReplaceRules()
        cachedEnabledRulesJson = nil
        updateHostEntityRules()
    }

    func reloadFromDisk() {
        cachedEnabledRulesJson = nil
        loadRules()
        rulesVersion += 1
    }

    private func persistAllRules() {
        rulesVersion += 1
        cachedEnabledRulesJson = nil
        do {
            try database.replaceAllReplaceRules(rules)
        } catch {
            Logger.error(error, context: "写入替换规则")
        }
        updateHostEntityRules()
    }

    private func persistSingleRule(_ rule: ReplaceRule) {
        rulesVersion += 1
        cachedEnabledRulesJson = nil
        do {
            try database.upsertReplaceRule(rule)
        } catch {
            Logger.error(error, context: "写入单条替换规则")
        }
        updateHostEntityRules()
    }

    private func updateHostEntityRules(json: String? = nil) {
        let payload = json ?? (try? LegadoWebBookClient.encodeJSON(rules)) ?? "[]"
        LegadoHostEntityStore.updateReplaceRulesJson(payload)
    }

    // MARK: - 规则管理

    func addRule(_ rule: ReplaceRule) -> Bool {
        if rules.contains(where: { $0.id == rule.id }) { return false }
        rules.append(rule)
        persistSingleRule(rule)
        return true
    }

    func updateRule(_ rule: ReplaceRule) -> Bool {
        guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return false }
        rules[index] = rule
        persistSingleRule(rule)
        return true
    }

    func deleteRule(id: Int64) -> Bool {
        rules.removeAll { $0.id == id }
        rulesVersion += 1
        cachedEnabledRulesJson = nil
        do {
            try database.deleteReplaceRules(ids: [id])
        } catch {
            Logger.error(error, context: "删除替换规则")
        }
        updateHostEntityRules()
        return true
    }

    func toggleRule(id: Int64, enable: Bool) -> Bool {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return false }
        rules[index].enabled = enable
        persistSingleRule(rules[index])
        return true
    }

    func importRules(from jsonString: String) -> Int {
        guard let data = jsonString.data(using: .utf8) else { return 0 }
        let importedRules = Self.decodeImportRules(from: data)
        guard !importedRules.isEmpty else { return 0 }

        var count = 0
        for rule in importedRules {
            if let existingIndex = rules.firstIndex(where: { $0.id == rule.id }) {
                rules[existingIndex] = rule
            } else {
                rules.append(rule)
            }
            count += 1
        }
        if count > 0 { persistAllRules() }
        return count
    }

    func importRules(from url: URL) async -> Int {
        do {
            let (data, _) = try await PlatformHTTP.sharedSession.data(from: url)
            guard let jsonString = String(data: data, encoding: .utf8) else { return 0 }
            return importRules(from: jsonString)
        } catch {
            Logger.error(error, context: "从 URL 导入替换规则")
            return 0
        }
    }

    private static func makeStrictImportDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.userInfo[.replaceRuleStrictImportValidation] = true
        return decoder
    }

    private static func decodeImportRules(from data: Data) -> [ReplaceRule] {
        if let rules = try? makeStrictImportDecoder().decode([ReplaceRule].self, from: data) {
            return rules.compactMap(sanitizeImportedRule)
        }
        guard let objects = (try? JSONSerialization.jsonObject(with: data)) as? [Any], !objects.isEmpty else {
            return []
        }
        return objects.compactMap { element in
            guard let dict = element as? [String: Any],
                  let pattern = dict["pattern"] as? String,
                  !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  JSONSerialization.isValidJSONObject(dict),
                  let ruleData = try? JSONSerialization.data(withJSONObject: dict),
                  let rule = try? makeStrictImportDecoder().decode(ReplaceRule.self, from: ruleData) else {
                return nil
            }
            return sanitizeImportedRule(rule)
        }
    }

    private static func sanitizeImportedRule(_ rule: ReplaceRule) -> ReplaceRule? {
        var normalized = rule
        normalized.name = normalized.name.trimmingCharacters(in: .whitespacesAndNewlines)
        normalized.pattern = normalized.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.pattern.isEmpty else { return nil }
        return normalized
    }

    func clearAllRules() {
        rules.removeAll()
        do {
            try database.deleteAllReplaceRules()
        } catch {
            Logger.error(error, context: "清空替换规则")
        }
        rulesVersion += 1
        cachedEnabledRulesJson = nil
        updateHostEntityRules(json: "[]")
    }

    // MARK: - 分组管理与批量操作

    var allGroups: [String] {
        Set(rules.compactMap { $0.group?.isEmpty == false ? $0.group : nil }).sorted()
    }

    func renameGroup(_ oldName: String, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        for i in rules.indices where rules[i].group == oldName {
            rules[i].group = trimmed.isEmpty ? nil : trimmed
        }
        persistAllRules()
    }

    func enableGroup(_ groupName: String) { setGroupEnabled(groupName, enabled: true) }
    func disableGroup(_ groupName: String) { setGroupEnabled(groupName, enabled: false) }

    private func setGroupEnabled(_ groupName: String, enabled: Bool) {
        let isUngrouped = groupName == "未分组"
        for i in rules.indices {
            let g = rules[i].group
            if isUngrouped ? (g == nil || g?.isEmpty == true) : (g == groupName) {
                rules[i].enabled = enabled
            }
        }
        persistAllRules()
    }

    func deleteGroup(_ groupName: String) {
        let isUngrouped = groupName == "未分组"
        rules.removeAll {
            let g = $0.group
            return isUngrouped ? (g == nil || g?.isEmpty == true) : (g == groupName)
        }
        persistAllRules()
    }

    func moveRulesToGroup(ids: Set<Int64>, targetGroup: String?) {
        let trimmed = targetGroup?.trimmingCharacters(in: .whitespacesAndNewlines)
        for i in rules.indices where ids.contains(rules[i].id) {
            rules[i].group = (trimmed?.isEmpty ?? true) ? nil : trimmed
        }
        persistAllRules()
    }

    func enableAll() {
        for i in rules.indices { rules[i].enabled = true }
        persistAllRules()
    }

    func disableAll() {
        for i in rules.indices { rules[i].enabled = false }
        persistAllRules()
    }

    func deleteMultiple(ids: Set<Int64>) {
        rules.removeAll { ids.contains($0.id) }
        rulesVersion += 1
        cachedEnabledRulesJson = nil
        do {
            try database.deleteReplaceRules(ids: Array(ids))
        } catch {
            Logger.error(error, context: "批量删除替换规则")
        }
        updateHostEntityRules()
    }

    func moveRules(from source: IndexSet, to destination: Int) {
        rules.move(fromOffsets: source, toOffset: destination)
        for i in rules.indices { rules[i].order = i }
        persistAllRules()
    }

    func exportRules() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(rules),
              let jsonString = String(data: data, encoding: .utf8) else { return "[]" }
        return jsonString
    }

    func testRuleAsync(_ rule: ReplaceRule, on text: String) async -> String {
        let pattern = rule.pattern
        let replacement = rule.replacement
        let isRegex = rule.isRegex == true
        let timeoutMs = Int64(rule.timeoutMillisecond ?? 2000)
        return (try? await LegadoIO.run {
            LegadoWebBookClient.testReplaceRule(
                text: text,
                pattern: pattern,
                replacement: replacement,
                isRegex: isRegex,
                timeoutMs: timeoutMs
            )
        }) ?? text
    }

    func validateJavaRegexAsync(_ pattern: String) async -> String? {
        (try? await LegadoIO.run {
            LegadoWebBookClient.validateJavaRegex(pattern)
        }) ?? nil
    }

    // MARK: - 应用替换规则（100% 委托给 JVM ContentProcessor / ReplaceRuleEngine，经 LegadoIO.run 隔离执行）

    private func hasEnabledRule(isTitle: Bool) -> Bool {
        rules.contains { rule in
            guard rule.enabled == true, !rule.pattern.isEmpty else { return false }
            return isTitle ? (rule.scopeTitle == true) : (rule.scopeContent != false)
        }
    }

    private func enabledRulesJsonSnapshot() -> String {
        if let cached = cachedEnabledRulesJson { return cached }
        let enabled = rules.filter { $0.enabled == true && !$0.pattern.isEmpty }
        guard !enabled.isEmpty,
              let data = try? JSONEncoder().encode(enabled),
              let json = String(data: data, encoding: .utf8) else {
            cachedEnabledRulesJson = ""
            return ""
        }
        cachedEnabledRulesJson = json
        return json
    }

    func applyRulesAsync(to content: String, bookName: String? = nil, origin: String? = nil, isTitle: Bool = false) async -> String {
        guard !content.isEmpty, hasEnabledRule(isTitle: isTitle) else { return content }
        let rulesJson = enabledRulesJsonSnapshot()
        guard !rulesJson.isEmpty else { return content }
        return (try? await LegadoIO.run {
            if isTitle {
                return LegadoWebBookClient.processDisplayTitle(
                    title: content, bookName: bookName, origin: origin, rulesJson: rulesJson
                )
            }
            let dummyBook = Book(bookUrl: origin ?? "", bookname: bookName ?? "", bookSourceUrl: origin)
            return LegadoWebBookClient.processChapterContent(
                book: dummyBook, chapter: nil, rawContent: content, rulesJson: rulesJson,
                includeTitle: false, useReplace: true, removeSameTitle: false
            )
        }) ?? content
    }

    func processChapterContentAsync(
        rawContent: String,
        book: Book,
        chapter: Chapter?,
        useReplace: Bool = true,
        reSegment: Bool = false,
        chineseConverterType: Int = 0,
        removeSameTitle: Bool = false
    ) async -> String {
        let effectiveReplace = useReplace && hasEnabledRule(isTitle: false)
        let rulesJson = effectiveReplace ? enabledRulesJsonSnapshot() : "[]"
        if !effectiveReplace && !reSegment && chineseConverterType == 0 && !removeSameTitle {
            return rawContent
        }
        return (try? await LegadoIO.run {
            LegadoWebBookClient.processChapterContent(
                book: book,
                chapter: chapter,
                rawContent: rawContent,
                rulesJson: rulesJson.isEmpty ? "[]" : rulesJson,
                includeTitle: false,
                useReplace: effectiveReplace,
                reSegment: reSegment,
                chineseConverterType: chineseConverterType,
                adaptSpecialStyle: false,
                removeSameTitle: removeSameTitle
            )
        }) ?? rawContent
    }
}
