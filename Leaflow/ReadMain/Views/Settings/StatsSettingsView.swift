import SwiftUI

struct StatsSettingsView: View {
    @ObservedObject private var observedReadingStatisticsService = ReadingStatisticsService.shared

    @EnvironmentObject private var settings: ReadingSettings
    @State private var goalMinutes = ReadingStatisticsService.shared.dailyGoalMinutes
    @State private var yearlyGoalBooks = ReadingStatisticsService.shared.yearlyGoalBooks
    @State private var showClearAlert = false

    private var totalRecords: Int {
        ReadingStatisticsService.shared.records.count
    }

    private var totalStats: TotalStat {
        ReadingStatisticsService.shared.totalStats()
    }

    var body: some View {
        List {
            // MARK: - 显示控制
            Section {
                Toggle(isOn: ObservedObject(wrappedValue: settings).projectedValue.showStatisticsTab) {
                    AppThemeSettingsLabel("显示底栏入口", systemImage: "chart.bar.fill")
                }
            } header: {
                Text("显示")
            } footer: {
                Text("关闭后底部第三个入口会隐藏。")
            }
            .glassListMultiRowSection()

            // MARK: - 每日目标
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        AppThemeSettingsLabel("每日目标", systemImage: "target")
                        Spacer()
                        Text(goalMinutes > 0 ? "\(goalMinutes) 分钟" : "未设定")
                            .appThemeText(.secondary)
                    }

                    Slider(
                        value: Binding(
                            get: { Double(goalMinutes) },
                            set: {
                                goalMinutes = Int($0)
                                ReadingStatisticsService.shared.dailyGoalMinutes = goalMinutes
                            }
                        ),
                        in: 0...240,
                        step: 15
                    )

                    HStack {
                        Text("0")
                        Spacer()
                        Text("1小时")
                        Spacer()
                        Text("2小时")
                        Spacer()
                        Text("4小时")
                    }
                    .font(.caption2)
                    .appThemeText(.tertiary)
                }
            } header: {
                Text("每日目标")
            } footer: {
                Text("设为 0 表示不启用目标。阅读和听书时长都计入目标进度。")
            }
            .glassListMultiRowSection()

            // MARK: - 年度目标
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        AppThemeSettingsLabel("年度阅读目标", systemImage: "books.vertical.fill")
                        Spacer()
                        let booksThisYear = ReadingStatisticsService.shared.booksThisYear()
                        if yearlyGoalBooks > 0 {
                            Text("\(booksThisYear) / \(yearlyGoalBooks) 本")
                                .appThemeText(.secondary)
                        } else {
                            Text("未设定")
                                .appThemeText(.secondary)
                        }
                    }

                    Slider(
                        value: Binding(
                            get: { Double(yearlyGoalBooks) },
                            set: {
                                yearlyGoalBooks = Int($0)
                                ReadingStatisticsService.shared.yearlyGoalBooks = yearlyGoalBooks
                            }
                        ),
                        in: 0...100,
                        step: 1
                    )

                    HStack {
                        Text("0")
                        Spacer()
                        Text("12本")
                        Spacer()
                        Text("24本")
                        Spacer()
                        Text("52本")
                        Spacer()
                        Text("100本")
                    }
                    .font(.caption2)
                    .appThemeText(.tertiary)
                }
            } header: {
                Text("年度目标")
            } footer: {
                Text("设为 0 表示不启用年度目标。统计页会展示年度进度条。")
            }
            .glassListMultiRowSection()

            // MARK: - 连续天数规则
            Section {
                HStack {
                    AppThemeSettingsLabel("最低计入时长", systemImage: "timer")
                    Spacer()
                    Text("1 分钟")
                        .appThemeText(.secondary)
                }
            } header: {
                Text("连续天数")
            } footer: {
                Text("每日阅读或听书累计超过 1 分钟才计入连续天数。")
            }
            .glassListMultiRowSection()

            // MARK: - 数据概览
            Section {
                HStack {
                    Text("统计记录数")
                    Spacer()
                    Text("\(totalRecords) 条")
                        .appThemeText(.secondary)
                }

                HStack {
                    Text("统计天数")
                    Spacer()
                    Text("\(totalStats.totalDays) 天")
                        .appThemeText(.secondary)
                }

                HStack {
                    Text("统计书籍")
                    Spacer()
                    Text("\(totalStats.totalBooks) 本")
                        .appThemeText(.secondary)
                }

                HStack {
                    Text("累计阅读")
                    Spacer()
                    Text(formatDuration(totalStats.totalSeconds))
                        .appThemeText(.secondary)
                }

                HStack {
                    Text("累计听书")
                    Spacer()
                    Text(formatDuration(totalStats.totalListeningSeconds))
                        .appThemeText(.secondary)
                }

                HStack {
                    Text("最长连续")
                    Spacer()
                    Text("\(ReadingStatisticsService.shared.longestStreak()) 天")
                        .appThemeText(.secondary)
                }
            } header: {
                Text("数据概览")
            }
            .glassListMultiRowSection()

            // MARK: - 危险操作
            Section {
                Button(role: .destructive) {
                    showClearAlert = true
                } label: {
                    HStack {
                        Label("清空所有统计数据", systemImage: "trash")
                        Spacer()
                    }
                }
            } header: {
                Text("数据管理")
            } footer: {
                Text("清空后无法恢复，建议先在「备份与恢复」中导出备份。")
            }
            .glassListMultiRowSection()
        }
        .glassSettingsListStyle()
        .navigationTitle("统计与分析")
        .navigationBarTitleDisplayMode(.inline)
        .alert("确认清空？", isPresented: $showClearAlert) {
            Button("清空", role: .destructive) {
                ReadingStatisticsService.shared.clearAllRecords()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清空所有阅读和听书统计记录，此操作不可撤销。")
        }
    }

    private func formatDuration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)秒" }
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        return h > 0 ? "\(h)小时\(m)分钟" : "\(m)分钟"
    }
}
