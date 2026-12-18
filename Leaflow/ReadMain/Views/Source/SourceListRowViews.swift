import SwiftUI

// MARK: - 通用子视图组件

struct SourceFeatureTag: View {
    let text: String
    let color: Color
    
    var body: some View {
        Text(text)
            .font(.themed(size: 9, weight: .medium))
            .foregroundColor(color)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(color.opacity(0.15))
            .cornerRadius(3)
    }
}

struct SelectionToolbarButton: View {
    let icon: String
    let title: String
    let color: Color
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.title3)
                Text(title)
                    .font(.themed(.caption2))
            }
            .foregroundColor(color)
            .frame(maxWidth: .infinity)
        }
    }
}

struct SourceFeatureRow: View {
    let name: String
    let supported: Bool
    
    var body: some View {
        HStack {
            Text(name)
            Spacer()
            Image(systemName: supported ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundColor(supported ? .green : .gray)
        }
    }
}

// MARK: - 懒加载配置行（使用 Equatable 优化）
struct LazySourceRow: View, Equatable {
    let source: BookSource
    let isSelecting: Bool
    let isSelected: Bool
    let onToggle: (Bool) -> Void
    let onSelect: () -> Void
    let onEnterSelectMode: () -> Void
    let onViewDetail: () -> Void
    let onTest: () -> Void
    let onEdit: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    var onLogin: (() -> Void)? = nil
    var onMoveToGroup: (() -> Void)? = nil
    var onExport: (() -> Void)? = nil
    
    // Equatable - 只比较会影响渲染的属性
    static func == (lhs: LazySourceRow, rhs: LazySourceRow) -> Bool {
        lhs.source.id == rhs.source.id &&
        lhs.source.bookSourceName == rhs.source.bookSourceName &&
        lhs.source.bookSourceGroup == rhs.source.bookSourceGroup &&
        lhs.source.enabled == rhs.source.enabled &&
        lhs.isSelecting == rhs.isSelecting &&
        lhs.isSelected == rhs.isSelected
    }
    
    var body: some View {
        HStack(spacing: 12) {
            // 选择模式下的选择框
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundColor(isSelected ? .accentColor : .gray)
                    .onTapGesture {
                        onSelect()
                    }
            }
            
            // 配置信息
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(source.bookSourceName)
                        .font(.themed(.body))
                        .lineLimit(1)
                    
                    // 功能标签
                    if source.searchUrl != nil && !source.searchUrl!.isEmpty {
                        SourceFeatureTag(text: "搜", color: .blue)
                    }
                    if source.exploreUrl != nil && !source.exploreUrl!.isEmpty {
                        SourceFeatureTag(text: "发", color: .green)
                    }
                }
                
                Text(source.bookSourceGroup ?? "未分组")
                    .font(.themed(.caption))
                    .appThemeText(.secondary)
                    .lineLimit(1)
            }
            
            Spacer()
            
            // 快速开关
            if !isSelecting {
                Toggle("", isOn: Binding(
                    get: { source.enabled == true },
                    set: { onToggle($0) }
                ))
                .labelsHidden()
                .tint(.green)
                .accessibilityIdentifier("source.enabled.\(source.bookSourceName)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .overlay {
            // 仅在选择模式下添加全行点击手势，避免拦截 Toggle 的 tap 事件
            if isSelecting {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { onSelect() }
            }
        }
        .contextMenu {
            Button {
                onViewDetail()
            } label: {
                Label("查看详情", systemImage: "info.circle")
            }
            
            Button {
                onTest()
            } label: {
                Label("测试配置", systemImage: "testtube.2")
            }
            
            Button {
                onEdit()
            } label: {
                Label("编辑配置", systemImage: "pencil")
            }
            
            // 登录按钮
            if source.loginUrl != nil && !(source.loginUrl?.isEmpty ?? true) {
                Button {
                    onLogin?()
                } label: {
                    Label("登录", systemImage: "person.badge.key")
                }
            }
            
            Button {
                onEnterSelectMode()
            } label: {
                Label("选择此配置", systemImage: "checkmark.circle")
            }
            
            Divider()
            
            Button {
                onToggle(source.enabled != true)
            } label: {
                Label(
                    source.enabled == true ? "禁用配置" : "启用配置",
                    systemImage: source.enabled == true ? "pause.circle" : "play.circle"
                )
            }
            
            Button {
                onMoveToGroup?()
            } label: {
                Label("移动到分组", systemImage: "folder.badge.gearshape")
            }
            
            Button {
                onExport?()
            } label: {
                Label("导出配置文件", systemImage: "square.and.arrow.up")
            }
            
            Button {
                onCopy()
            } label: {
                Label("复制配置", systemImage: "doc.on.doc")
            }
            
            Divider()
            
            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("删除配置", systemImage: "trash")
            }
        }
    }
}

// MARK: - 旧版配置行视图（保留兼容）
struct SourceRowView: View {
    let source: BookSource
    let isSelecting: Bool
    let isSelected: Bool
    let onToggle: (Bool) -> Void
    let onSelect: () -> Void
    let onLongPress: () -> Void
    let onViewDetail: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    
    var body: some View {
        HStack(spacing: 12) {
            // 选择模式下的选择框
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundColor(isSelected ? .accentColor : .gray)
                    .onTapGesture {
                        onSelect()
                    }
            }
            
            // 配置信息
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(source.bookSourceName)
                            .font(.themed(.body))
                            .lineLimit(1)
                        
                        // 功能标签
                        if source.searchUrl != nil && !source.searchUrl!.isEmpty {
                            SourceFeatureTag(text: "搜", color: .blue)
                        }
                        if source.exploreUrl != nil && !source.exploreUrl!.isEmpty {
                            SourceFeatureTag(text: "发", color: .green)
                        }
                    }
                    
                    Text(source.bookSourceGroup ?? "未分组")
                        .font(.themed(.caption))
                        .appThemeText(.secondary)
                        .lineLimit(1)
                }
                
                Spacer()
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isSelecting {
                    onSelect()
                }
            }
            .onLongPressGesture {
                onLongPress()
            }
            
            // 快速开关
            if !isSelecting {
                Toggle("", isOn: Binding(
                    get: { source.enabled == true },
                    set: { onToggle($0) }
                ))
                .labelsHidden()
                .tint(.green)
                .accessibilityIdentifier("source.enabled.\(source.bookSourceName)")
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button {
                onViewDetail()
            } label: {
                Label("查看详情", systemImage: "info.circle")
            }
            
            Divider()
            
            Button {
                onToggle(source.enabled != true)
            } label: {
                Label(
                    source.enabled == true ? "禁用配置" : "启用配置",
                    systemImage: source.enabled == true ? "pause.circle" : "play.circle"
                )
            }
            
            Button {
                onCopy()
            } label: {
                Label("复制配置", systemImage: "doc.on.doc")
            }
            
            Divider()
            
            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("删除配置", systemImage: "trash")
            }
        }
    }
}
