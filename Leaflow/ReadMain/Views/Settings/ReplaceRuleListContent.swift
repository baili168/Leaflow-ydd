import SwiftUI

struct ReplaceRuleListContent: View {
    @ObservedObject var replaceService: ReplaceRuleService
    let rules: [ReplaceRule]
    let groupedRules: [ReplaceRuleGroup]
    let enabledCount: Int
    @Binding var collapsedGroups: Set<String>
    @Binding var editingRule: ReplaceRule?
    @Binding var renameGroupName: String?
    @Binding var renameGroupNewName: String
    @Binding var deleteGroupName: String?

    var body: some View {
        List {
            Group {
                if rules.isEmpty {
                    ReplaceRuleEmptyStateView()
                } else {
                    ReplaceRuleSummarySection(totalCount: rules.count, enabledCount: enabledCount)

                    ForEach(groupedRules) { group in
                        ReplaceRuleGroupSectionView(
                            replaceService: replaceService,
                            group: group,
                            groupCount: groupedRules.count,
                            collapsedGroups: $collapsedGroups,
                            editingRule: $editingRule,
                            renameGroupName: $renameGroupName,
                            renameGroupNewName: $renameGroupNewName,
                            deleteGroupName: $deleteGroupName
                        )
                    }
                }
            }
            .glassListMultiRowSection()
        }
    }
}

private struct ReplaceRuleSummarySection: View {
    let totalCount: Int
    let enabledCount: Int

    var body: some View {
        Section {
            HStack {
                Label("共 \(totalCount) 条规则", systemImage: "text.badge.checkmark")
                Spacer()
                Text("\(enabledCount) 条启用")
                    .appThemeText(.secondary)
            }
            .font(.subheadline)
        }
    }
}

private struct ReplaceRuleGroupSectionView: View {
    @ObservedObject var replaceService: ReplaceRuleService
    let group: ReplaceRuleGroup
    let groupCount: Int
    @Binding var collapsedGroups: Set<String>
    @Binding var editingRule: ReplaceRule?
    @Binding var renameGroupName: String?
    @Binding var renameGroupNewName: String
    @Binding var deleteGroupName: String?

    private var isCollapsed: Bool {
        collapsedGroups.contains(group.group)
    }

    var body: some View {
        Section {
            if !isCollapsed {
                ForEach(group.rules) { rule in
                    ReplaceRuleRow(rule: rule) {
                        editingRule = rule
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            _ = replaceService.deleteRule(id: rule.id)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button {
                            _ = replaceService.toggleRule(id: rule.id, enable: !(rule.enabled ?? true))
                        } label: {
                            Label(
                                rule.enabled == true ? "禁用" : "启用",
                                systemImage: rule.enabled == true ? "pause.circle" : "play.circle"
                            )
                        }
                        .tint(rule.enabled == true ? .orange : .green)
                    }
                }
                .onMove { source, destination in
                    replaceService.moveRules(from: source, to: destination)
                }
                .moveDisabled(groupCount > 1)
            }
        } header: {
            ReplaceRuleGroupHeaderView(
                replaceService: replaceService,
                group: group,
                isCollapsed: isCollapsed,
                collapsedGroups: $collapsedGroups,
                renameGroupName: $renameGroupName,
                renameGroupNewName: $renameGroupNewName,
                deleteGroupName: $deleteGroupName
            )
        }
    }
}

private struct ReplaceRuleGroupHeaderView: View {
    @ObservedObject var replaceService: ReplaceRuleService
    let group: ReplaceRuleGroup
    let isCollapsed: Bool
    @Binding var collapsedGroups: Set<String>
    @Binding var renameGroupName: String?
    @Binding var renameGroupNewName: String
    @Binding var deleteGroupName: String?

    private var enabledInGroup: Int {
        group.rules.filter { $0.enabled == true }.count
    }

    private var otherGroups: [String] {
        replaceService.allGroups.filter { $0 != group.group }
    }

    var body: some View {
        HStack {
            collapseButton
            Spacer()
            groupMenu
        }
    }

    private var collapseButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                if isCollapsed {
                    collapsedGroups.remove(group.group)
                } else {
                    collapsedGroups.insert(group.group)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.caption2)
                    .appThemeText(.secondary)
                Text(group.group)
                Text("\(enabledInGroup)/\(group.rules.count)")
                    .font(.caption2)
                    .appThemeText(.secondary)
            }
        }
        .buttonStyle(.plain)
    }

    private var groupMenu: some View {
        Menu {
            Button {
                replaceService.enableGroup(group.group)
            } label: {
                Label("全部启用", systemImage: "checkmark.circle")
            }

            Button {
                replaceService.disableGroup(group.group)
            } label: {
                Label("全部禁用", systemImage: "xmark.circle")
            }

            if group.group != "未分组" {
                Divider()

                Button {
                    renameGroupNewName = group.group
                    renameGroupName = group.group
                } label: {
                    Label("重命名", systemImage: "pencil")
                }

                if !otherGroups.isEmpty || group.group != "未分组" {
                    moveGroupMenu
                }
            }

            Divider()

            Button(role: .destructive) {
                deleteGroupName = group.group
            } label: {
                Label("删除整组", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.caption)
                .appThemeText(.secondary)
        }
    }

    private var moveGroupMenu: some View {
        Menu {
            Button {
                moveGroup(to: nil)
            } label: {
                Text("未分组")
            }

            ForEach(otherGroups, id: \.self) { targetGroup in
                Button {
                    moveGroup(to: targetGroup)
                } label: {
                    Text(targetGroup)
                }
            }
        } label: {
            Label("移动到分组", systemImage: "folder")
        }
    }

    private func moveGroup(to targetGroup: String?) {
        let ids = Set(group.rules.map(\.id))
        replaceService.moveRulesToGroup(ids: ids, targetGroup: targetGroup)
    }
}

private struct ReplaceRuleRow: View {
    let rule: ReplaceRule
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack {
                ruleText
                Spacer()
                statusDot
            }
            .padding(.vertical, 2)
        }
    }

    private var ruleText: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(rule.name)
                    .font(.body)
                    .appThemeText(.primary)

                if rule.isRegex == true {
                    Text("正则")
                        .font(.caption2)
                        .foregroundColor(.blue)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.12))
                        .cornerRadius(4)
                }
            }

            ReplaceRulePatternLine(rule: rule)

            if let scope = rule.scope, !scope.isEmpty {
                Text("适用: \(scope)")
                    .font(.caption2)
                    .foregroundColor(.orange)
                    .lineLimit(1)
            }
        }
    }

    private var statusDot: some View {
        Circle()
            .fill(rule.enabled == true ? Color.green : Color.gray.opacity(0.3))
            .frame(width: 8, height: 8)
    }
}

private struct ReplaceRulePatternLine: View {
    let rule: ReplaceRule

    var body: some View {
        HStack(spacing: 4) {
            Text(rule.pattern)
                .font(.caption)
                .appThemeText(.secondary)
                .lineLimit(1)

            Image(systemName: "arrow.right")
                .font(.caption2)
                .appThemeText(.secondary)

            if rule.replacement.isEmpty {
                Text("(删除)")
                    .font(.caption)
                    .foregroundColor(.red.opacity(0.7))
            } else {
                Text(rule.replacement)
                    .font(.caption)
                    .appThemeText(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private struct ReplaceRuleEmptyStateView: View {
    var body: some View {
        Section {
            VStack(spacing: 16) {
                Image(systemName: "text.badge.xmark")
                    .font(.system(size: 48))
                    .appThemeAccent()

                Text("暂无替换净化规则")
                    .font(.headline)
                    .appThemeText(.secondary)

                Text("替换净化可以自动处理章节内容中的广告、乱码等干扰文本。\n点击右上角菜单添加规则或从外部导入。")
                    .font(.caption)
                    .appThemeText(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        }
    }
}
