import SwiftUI
import Charts

// MARK: - 阅读统计主页面（连续滚动式布局，灵感来自 Apple Fitness / Bookly / StoryGraph）

struct ReadingStatsView: View {
    @EnvironmentObject private var statsService: ReadingStatisticsService

    @State private var animateRing = false
    @State private var calendarDate = Date()
    @State private var showAllBooks = false

    private let readColor = Color.blue
    private let listenColor = Color.orange
    private let streakColor = Color.red

    var body: some View {
        LFNavigationStack {
            Group {
                statsScrollContent
                    .navigationTitle("阅读统计")
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            NavigationLink {
                                StatsSettingsView()
                            } label: {
                                Image(systemName: "gearshape")
                                    .font(.system(size: 15, weight: .medium))
                                    .appThemeText(.secondary)
                            }
                        }
                    }
            }
            .background { ColorMixedBackground(tabPage: .stats).ignoresSafeArea() }
            .lfToolbarBackground(.visible, for: .tabBar)
            .onAppear { withAnimation(.easeOut(duration: 0.8).delay(0.15)) { animateRing = true } }
        }
    }

    private var statsScrollContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                todayHeroCard
                weekSparkCard
                trendChartCard
                monthCalendarCard
                yearProgressCard
                personalRecordsCard
                bookRankingCard
                cumulativeStrip
            }
            .padding(.top, 8)
        }
        .appThemeText(.primary)
    }

    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    // MARK: - 1. 今日总览 Hero
    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    private var todayHeroCard: some View {
        let todayRead = statsService.todaySeconds()
        let todayListen = statsService.todayListeningSeconds()
        let todayTotal = todayRead + todayListen
        let goalMin = statsService.dailyGoalMinutes
        let streak = statsService.streakDays()

        // 总进度：阅读 + 听书 合并对目标
        let totalProg = goalMin > 0
            ? min(Double(todayTotal) / Double(goalMin * 60), 1.0)
            : 0.0

        return VStack(spacing: 18) {
            // 单环 + 中心数字
            ZStack {
                // 轨道
                Circle()
                    .stroke(Color.primary.opacity(0.06), lineWidth: 14)
                    .frame(width: 140, height: 140)

                // 进度环：蓝橙渐变
                if goalMin > 0 {
                    Circle()
                        .trim(from: 0, to: animateRing ? totalProg : 0)
                        .stroke(
                            AngularGradient(
                                colors: [readColor, listenColor, readColor],
                                center: .center,
                                startAngle: .degrees(-90),
                                endAngle: .degrees(270)
                            ),
                            style: StrokeStyle(lineWidth: 14, lineCap: .round)
                        )
                        .frame(width: 140, height: 140)
                        .rotationEffect(.degrees(-90))
                        .shadow(color: readColor.opacity(0.2), radius: 4, y: 2)
                }

                // 中心
                VStack(spacing: 2) {
                    Text(fmtLarge(todayTotal))
                        .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                        .lfNumericContentTransition()
                    if goalMin > 0 {
                        Text("目标 \(goalMin) 分钟")
                            .font(.themed(.caption2))
                            .appThemeText(.secondary)
                    } else {
                        Text("今日合计")
                            .font(.themed(.caption2))
                            .appThemeText(.secondary)
                    }
                }
            }
            .padding(.top, 8)

            // 阅读/听书拆分条
            if todayTotal > 0 {
                VStack(spacing: 6) {
                    GeometryReader { geo in
                        let readRatio = CGFloat(todayRead) / CGFloat(max(todayTotal, 1))
                        HStack(spacing: 1.5) {
                            if todayRead > 0 {
                                Capsule().fill(LinearGradient(colors: [readColor, readColor.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                                    .frame(width: max(geo.size.width * readRatio, 4))
                            }
                            if todayListen > 0 {
                                Capsule().fill(LinearGradient(colors: [listenColor, listenColor.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                                    .frame(width: max(geo.size.width * (1 - readRatio), 4))
                            }
                        }
                    }
                    .frame(height: 8)
                    .clipShape(Capsule())

                    HStack(spacing: 16) {
                        legendDot(color: readColor, text: "阅读 \(fmt(todayRead))")
                        legendDot(color: listenColor, text: "听书 \(fmt(todayListen))")
                    }
                    .font(.themed(.caption2))
                }
            }

            // 三列指标
            HStack(spacing: 0) {
                heroMetric(icon: "book.fill", label: "阅读", value: fmt(todayRead), color: readColor)
                heroDivider
                heroMetric(icon: "headphones", label: "听书", value: fmt(todayListen), color: listenColor)
                heroDivider
                heroMetric(icon: "flame.fill", label: "连续", value: "\(streak)天", color: streakColor)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 18)
        .glassStatCardStyle()
        .padding(.horizontal, 16)
    }

    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    // MARK: - 2. 本周概览 (7日迷你柱状)
    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    private var weekSparkCard: some View {
        let thisWeek = statsService.dailyStats(lastDays: 7)
        let lastWeek = statsService.dailyStats(lastDays: 14).prefix(7)
        let thisTotal = thisWeek.reduce(0) { $0 + $1.totalSeconds + $1.totalListeningSeconds }
        let lastTotal = lastWeek.reduce(0) { $0 + $1.totalSeconds + $1.totalListeningSeconds }
        let maxSec = thisWeek.map { $0.totalSeconds + $0.totalListeningSeconds }.max() ?? 1
        let activeDays = thisWeek.filter { $0.totalSeconds + $0.totalListeningSeconds > 0 }.count
        let delta = deltaPercent(thisTotal, lastTotal)

        return VStack(alignment: .leading, spacing: 12) {
            // 标题行
            HStack(alignment: .firstTextBaseline) {
                Text("本周")
                    .font(.themed(.headline))
                Spacer()
                if delta.0 != 0 {
                    HStack(spacing: 2) {
                        Image(systemName: delta.1 ? "arrow.up.right" : "arrow.down.right")
                            .font(.system(size: 9, weight: .bold))
                        Text("\(abs(delta.0))%")
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    }
                    .foregroundStyle(delta.1 ? .green : .red)
                }
                Text("vs 上周").font(.themed(.caption2)).appThemeText(.tertiary)
            }

            // 7 日迷你柱状
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(Array(thisWeek.enumerated()), id: \.element.date) { i, stat in
                    let sec = stat.totalSeconds + stat.totalListeningSeconds
                    let h = maxSec > 0 ? max(CGFloat(sec) / CGFloat(maxSec), 0.05) : 0.05
                    let isToday = stat.date == ReadingStatisticsService.todayKey()
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(
                                sec > 0
                                    ? LinearGradient(colors: [readColor, listenColor.opacity(0.6)], startPoint: .bottom, endPoint: .top)
                                    : LinearGradient(colors: [Color.primary.opacity(0.06), Color.primary.opacity(0.06)], startPoint: .bottom, endPoint: .top)
                            )
                            .frame(height: 60 * h)
                            .frame(maxWidth: .infinity)
                        Text(weekDayShort(stat.date))
                            .font(.system(size: 9, weight: isToday ? .bold : .regular))
                            .appThemeText(isToday ? .primary : .tertiary)
                    }
                }
            }
            .frame(height: 70)

            // 摘要行
            HStack(spacing: 16) {
                summaryNum(fmt(thisTotal), label: "总时长")
                summaryNum("\(activeDays)", label: "活跃天")
                summaryNum(activeDays > 0 ? fmt(thisTotal / activeDays) : "—", label: "日均")
                Spacer()
            }
        }
        .padding(16)
        .glassStatCardStyle()
        .padding(.horizontal, 16)
    }

    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    // MARK: - 3. 月历视图 (日历 + 月汇总)
    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    private var monthCalendarCard: some View {
        let calendar = Calendar.current
        let year = calendar.component(.year, from: calendarDate)
        let month = calendar.component(.month, from: calendarDate)
        let data = statsService.dailyStats(year: year, month: month)
        let todayKey = ReadingStatisticsService.todayKey()

        // 月份信息
        var comps = DateComponents(); comps.year = year; comps.month = month; comps.day = 1
        let firstOfMonth = calendar.date(from: comps)!
        let firstWeekday = (calendar.component(.weekday, from: firstOfMonth) + 5) % 7 // Mon=0
        let daysInMonth = calendar.range(of: .day, in: .month, for: firstOfMonth)!.count

        // 汇总
        let totalSec = data.reduce(0) { $0 + $1.totalSeconds + $1.totalListeningSeconds }
        let activeDays = data.filter { $0.totalSeconds + $0.totalListeningSeconds > 0 }.count
        let maxDaySec = data.map { $0.totalSeconds + $0.totalListeningSeconds }.max() ?? 1
        let booksThisMonth = Set(
            statsService.records
                .filter { $0.date.hasPrefix(String(format: "%04d-%02d-", year, month)) }
                .map { $0.bookFingerprint }
        ).count

        let isCurrentMonth = year == calendar.component(.year, from: Date()) && month == calendar.component(.month, from: Date())

        return VStack(alignment: .leading, spacing: 12) {
            // 标题 + 导航
            HStack {
                Button { shiftMonth(-1) } label: {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                }
                .appThemeText(.secondary)

                Text(monthTitle(year: year, month: month))
                    .font(.themed(.headline))
                    .frame(minWidth: 90)

                Button { if !isCurrentMonth { shiftMonth(1) } } label: {
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                }
                .appThemeText(isCurrentMonth ? .tertiary : .secondary, opacity: isCurrentMonth ? 0.7 : 1)
                .disabled(isCurrentMonth)

                Spacer()

                Text("\(activeDays)天活跃")
                    .font(.themed(.caption2))
                    .appThemeText(.tertiary)
            }

            // 周几标题
            let weekdays = ["一", "二", "三", "四", "五", "六", "日"]
            HStack(spacing: 0) {
                ForEach(weekdays, id: \.self) { d in
                    Text(d)
                        .font(.system(size: 10, weight: .medium))
                        .appThemeText(.tertiary, opacity: 0.7)
                        .frame(maxWidth: .infinity)
                }
            }

            // 日历格子
            let totalCells = firstWeekday + daysInMonth
            let rows = (totalCells + 6) / 7
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 4) {
                ForEach(0..<(rows * 7), id: \.self) { idx in
                    let dayNum = idx - firstWeekday + 1
                    if dayNum >= 1 && dayNum <= daysInMonth {
                        let stat = data[dayNum - 1]
                        let sec = stat.totalSeconds + stat.totalListeningSeconds
                        let intensity = maxDaySec > 0 ? min(Double(sec) / Double(maxDaySec), 1.0) : 0
                        let isToday = stat.date == todayKey

                        ZStack {
                            if sec > 0 {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(readColor.opacity(0.15 + intensity * 0.55))
                            }
                            if isToday {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(readColor.opacity(0.6), lineWidth: 1.5)
                            }
                            Text("\(dayNum)")
                                .font(.system(size: 12, weight: isToday ? .bold : .regular, design: .rounded).monospacedDigit())
                                .appThemeText(sec > 0 ? .primary : .tertiary)
                        }
                        .frame(height: 32)
                    } else {
                        Color.clear.frame(height: 32)
                    }
                }
            }

            // 月汇总
            Divider().opacity(0.2)
            HStack(spacing: 0) {
                monthSummaryItem("总时长", fmt(totalSec))
                monthSummaryItem("活跃天", "\(activeDays)天")
                monthSummaryItem("书籍", "\(booksThisMonth)本")
                monthSummaryItem("日均", activeDays > 0 ? fmt(totalSec / activeDays) : "—")
            }
        }
        .padding(16)
        .glassStatCardStyle()
        .padding(.horizontal, 16)
    }

    private func monthSummaryItem(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(.caption, design: .rounded).bold().monospacedDigit())
            Text(label)
                .font(.system(size: 9))
                .appThemeText(.tertiary)
        }
        .frame(maxWidth: .infinity)
    }

    private func shiftMonth(_ delta: Int) {
        if let newDate = Calendar.current.date(byAdding: .month, value: delta, to: calendarDate) {
            withAnimation(.easeInOut(duration: 0.2)) { calendarDate = newDate }
        }
    }

    private func monthTitle(year: Int, month: Int) -> String {
        let currentYear = Calendar.current.component(.year, from: Date())
        return year == currentYear ? "\(month)月" : "\(year)年\(month)月"
    }

    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    // MARK: - 4. 年度进度
    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    private var yearProgressCard: some View {
        let year = Calendar.current.component(.year, from: Date())
        let monthly = statsService.monthlyBreakdown(year: year)
        let booksThisYear = statsService.booksThisYear()
        let yearGoal = statsService.yearlyGoalBooks
        let totalSecThisYear = statsService.totalSecondsThisYear()
        let currentMonth = Calendar.current.component(.month, from: Date())
        let maxMonthSec = monthly.map { $0.totalSeconds + $0.totalListeningSeconds }.max() ?? 1
        let monthNames = ["1月","2月","3月","4月","5月","6月","7月","8月","9月","10月","11月","12月"]

        return VStack(alignment: .leading, spacing: 14) {
            sectionHeader("\(year)年度", icon: "calendar.badge.clock", iconColor: .indigo)

            // 主数字行
            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(fmtLarge(totalSecThisYear))
                        .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                    Text("今年合计时长")
                        .font(.themed(.caption2)).appThemeText(.tertiary)
                }

                if yearGoal > 0 {
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(booksThisYear) / \(yearGoal)")
                            .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                        Text("年度阅读目标")
                            .font(.themed(.caption2)).appThemeText(.tertiary)
                    }
                } else {
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(booksThisYear)")
                            .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                        Text("本书")
                            .font(.themed(.caption2)).appThemeText(.tertiary)
                    }
                }
            }

            // 年度目标进度条
            if yearGoal > 0 {
                let progress = min(Double(booksThisYear) / Double(yearGoal), 1.0)
                VStack(alignment: .leading, spacing: 4) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.06))
                            Capsule()
                                .fill(LinearGradient(colors: [.indigo, .purple], startPoint: .leading, endPoint: .trailing))
                                .frame(width: geo.size.width * progress)
                        }
                    }
                    .frame(height: 8)
                    .clipShape(Capsule())

                    Text("已完成 \(Int(progress * 100))%")
                        .font(.system(size: 10, design: .rounded).monospacedDigit())
                        .appThemeText(.tertiary)
                }
            }

            // 月度柱状图
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(0..<12, id: \.self) { i in
                    let m = monthly[i]
                    let sec = m.totalSeconds + m.totalListeningSeconds
                    let h = maxMonthSec > 0 ? max(CGFloat(sec) / CGFloat(maxMonthSec), 0.04) : 0.04
                    let isCurrent = i + 1 == currentMonth
                    let isFuture = i + 1 > currentMonth

                    VStack(spacing: 3) {
                        if !isFuture {
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(
                                    isCurrent
                                        ? LinearGradient(colors: [.indigo, .purple.opacity(0.7)], startPoint: .bottom, endPoint: .top)
                                        : LinearGradient(colors: [readColor.opacity(0.7), readColor.opacity(0.3)], startPoint: .bottom, endPoint: .top)
                                )
                                .frame(height: 50 * h)
                        } else {
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                                .frame(height: 50 * 0.04)
                        }
                        Text(monthNames[i])
                            .font(.system(size: 7))
                            .appThemeText(isCurrent ? .primary : .tertiary, opacity: isCurrent ? 1 : 0.7)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 65)
        }
        .padding(16)
        .glassStatCardStyle()
        .padding(.horizontal, 16)
    }

    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    // MARK: - 近30日趋势
    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    private var trendChartCard: some View {
        let data = statsService.dailyStats(lastDays: 30)
        let maxMin = data.map { Double($0.totalSeconds + $0.totalListeningSeconds) / 60.0 }.max() ?? 1
        let totalSec = data.reduce(0) { $0 + $1.totalSeconds + $1.totalListeningSeconds }
        let activeDays = data.filter { $0.totalSeconds + $0.totalListeningSeconds > 0 }.count

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                sectionHeader("近30日", icon: "chart.bar.fill", iconColor: readColor)
                Spacer()
                HStack(spacing: 10) {
                    legendDot(color: readColor, text: "读")
                    legendDot(color: listenColor, text: "听")
                }
            }

            if #available(iOS 16.0, *) {
                Chart(data) { stat in
                let readMin = Double(stat.totalSeconds) / 60.0
                let listenMin = Double(stat.totalListeningSeconds) / 60.0
                if readMin > 0 {
                    BarMark(x: .value("日期", stat.date), y: .value("分钟", readMin))
                        .foregroundStyle(readColor.gradient)
                        .cornerRadius(2)
                }
                if listenMin > 0 {
                    BarMark(x: .value("日期", stat.date), y: .value("分钟", listenMin))
                        .foregroundStyle(listenColor.gradient)
                        .cornerRadius(2)
                }
            }
            .chartLegend(.hidden)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.3, dash: [4]))
                        .foregroundStyle(Color.primary.opacity(0.06))
                    AxisValueLabel {
                        if let d = v.as(Double.self) { Text("\(Int(d))分").font(.caption2).appThemeText(.tertiary, opacity: 0.7) }
                    }
                }
            }
            .chartYScale(domain: 0 ... max(maxMin * 1.15, 1))
                .frame(height: 130)
            } else {
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(data) { stat in
                        let readMin = Double(stat.totalSeconds) / 60
                        let listenMin = Double(stat.totalListeningSeconds) / 60
                        VStack(spacing: 0) {
                            Rectangle().fill(listenColor)
                                .frame(height: CGFloat(listenMin / max(maxMin, 1)) * 120)
                            Rectangle().fill(readColor)
                                .frame(height: CGFloat(readMin / max(maxMin, 1)) * 120)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(stat.date)，阅读\(Int(readMin))分钟，听书\(Int(listenMin))分钟")
                    }
                }
                .frame(height: 130, alignment: .bottom)
            }

            HStack(spacing: 16) {
                summaryNum(fmt(totalSec), label: "总时长")
                summaryNum("\(activeDays)", label: "活跃天")
                summaryNum(activeDays > 0 ? fmt(totalSec / activeDays) : "—", label: "日均")
                Spacer()
            }
        }
        .padding(16)
        .glassStatCardStyle()
        .padding(.horizontal, 16)
    }

    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    // MARK: - 个人纪录
    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    private var personalRecordsCard: some View {
        let allDaily = statsService.dailyStats(lastDays: 365)
        let total = statsService.totalStats()

        let bestDay = allDaily.max(by: {
            ($0.totalSeconds + $0.totalListeningSeconds) < ($1.totalSeconds + $1.totalListeningSeconds)
        })
        let bestDaySec = bestDay.map { $0.totalSeconds + $0.totalListeningSeconds } ?? 0
        let longest = statsService.longestStreak()
        let readMins = max(total.totalSeconds / 60, 1)
        let charPerMin = total.totalChars > 0 ? total.totalChars / readMins : 0
        let bestPages = allDaily.max(by: { $0.totalPages < $1.totalPages })

        return VStack(alignment: .leading, spacing: 12) {
            sectionHeader("个人纪录", icon: "trophy.fill", iconColor: .yellow)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                recordCell("🏆", "最佳单日", fmt(bestDaySec))
                recordCell("🔥", "最长连续", "\(longest)天")
                recordCell("⚡", "阅读速度", charPerMin > 0 ? "\(charPerMin)字/分" : "—")
                recordCell("📖", "最多翻页", (bestPages?.totalPages ?? 0) > 0 ? "\(bestPages!.totalPages)页" : "—")
            }
        }
        .padding(16)
        .glassStatCardStyle()
        .padding(.horizontal, 16)
    }

    private func recordCell(_ medal: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(medal).font(.system(size: 20))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.themed(.caption2)).appThemeText(.secondary)
                Text(value).font(.system(.subheadline, design: .rounded).bold()).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    // MARK: - 5. 书籍排行
    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    private var bookRankingCard: some View {
        let stats = statsService.bookStats()
        guard !stats.isEmpty else { return AnyView(EmptyView()) }

        let maxTotal = max(stats.first.map { $0.totalSeconds + $0.totalListeningSeconds } ?? 1, 1)
        let displayStats = showAllBooks ? stats : Array(stats.prefix(5))

        return AnyView(
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("书籍排行", icon: "list.number", iconColor: .orange)

                VStack(spacing: 12) {
                    ForEach(Array(displayStats.enumerated()), id: \.element.id) { idx, stat in
                        let bookTotal = stat.totalSeconds + stat.totalListeningSeconds
                        HStack(spacing: 10) {
                            ZStack {
                                if idx < 3 {
                                    Circle()
                                        .fill(LinearGradient(colors: rankGradient(idx), startPoint: .topLeading, endPoint: .bottomTrailing))
                                        .frame(width: 24, height: 24)
                                        .shadow(color: rankGradient(idx)[0].opacity(0.3), radius: 2, y: 1)
                                } else {
                                    Circle().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1).frame(width: 24, height: 24)
                                }
                                Text("\(idx + 1)")
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                                    .appThemeTextOrWhite(.secondary, inverted: idx < 3)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(stat.bookName).font(.themed(.subheadline).weight(.medium)).lineLimit(1)
                                    Spacer()
                                    Text(fmt(bookTotal)).font(.themed(.caption).bold().monospacedDigit()).appThemeText(.secondary)
                                }
                                GeometryReader { geo in
                                    let readW = geo.size.width * CGFloat(stat.totalSeconds) / CGFloat(maxTotal)
                                    let listenW = geo.size.width * CGFloat(stat.totalListeningSeconds) / CGFloat(maxTotal)
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.primary.opacity(0.05))
                                        HStack(spacing: 0) {
                                            if stat.totalSeconds > 0 {
                                                Capsule().fill(LinearGradient(colors: [readColor, readColor.opacity(0.7)], startPoint: .top, endPoint: .bottom)).frame(width: max(readW, 2))
                                            }
                                            if stat.totalListeningSeconds > 0 {
                                                Capsule().fill(LinearGradient(colors: [listenColor, listenColor.opacity(0.7)], startPoint: .top, endPoint: .bottom)).frame(width: max(listenW, 2))
                                            }
                                        }
                                    }
                                }
                                .frame(height: 5).clipShape(Capsule())
                            }
                        }
                    }
                }

                if stats.count > 5 {
                    Button {
                        withAnimation(.easeInOut(duration: 0.25)) { showAllBooks.toggle() }
                    } label: {
                        HStack {
                            Spacer()
                            Text(showAllBooks ? "收起" : "查看全部 \(stats.count) 本")
                                .font(.themed(.caption))
                            Image(systemName: showAllBooks ? "chevron.up" : "chevron.down")
                                .font(.caption2)
                            Spacer()
                        }
                        .appThemeText(.secondary)
                        .padding(.top, 4)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .glassStatCardStyle()
            .padding(.horizontal, 16)
        )
    }

    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    // MARK: - 10. 累计数据横条
    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    private var cumulativeStrip: some View {
        let total = statsService.totalStats()
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                OverviewChip(icon: "clock.fill", label: "累计阅读", value: fmt(total.totalSeconds), color: readColor)
                OverviewChip(icon: "waveform", label: "累计听书", value: fmt(total.totalListeningSeconds), color: listenColor)
                OverviewChip(icon: "books.vertical.fill", label: "书籍", value: "\(total.totalBooks)本", color: .green)
                OverviewChip(icon: "character.cursor.ibeam", label: "字数", value: fmtChars(total.totalChars), color: .purple)
                OverviewChip(icon: "doc.text", label: "翻页", value: "\(total.totalPages)页", color: .indigo)
            }
            .padding(.horizontal, 16)
        }
    }

    // ━━━━━━━━━━━━━━━━━━━
    // MARK: - 公用组件
    // ━━━━━━━━━━━━━━━━━━━

    private func heroMetric(icon: String, label: String, value: String, color: Color) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [color, color.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                .frame(width: 30, height: 30)
                .background(color.opacity(0.12), in: Circle())
            Text(value).font(.themed(.subheadline).bold().monospacedDigit())
            Text(label).font(.themed(.caption2)).appThemeText(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var heroDivider: some View {
        Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 0.5, height: 48)
    }

    private func sectionHeader(_ title: String, icon: String, iconColor: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [iconColor, iconColor.opacity(0.7)], startPoint: .top, endPoint: .bottom))
            Text(title).font(.themed(.headline))
        }
    }

    private func legendDot(color: Color, text: String) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.themed(.caption2)).appThemeText(.secondary)
        }
    }

    private func summaryNum(_ value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
            Text(label).font(.system(size: 9)).appThemeText(.tertiary)
        }
    }

    private func rankGradient(_ index: Int) -> [Color] {
        switch index {
        case 0: [Color(red: 1, green: 0.84, blue: 0), Color(red: 0.95, green: 0.7, blue: 0.1)]
        case 1: [Color(red: 0.75, green: 0.75, blue: 0.78), Color(red: 0.6, green: 0.6, blue: 0.65)]
        case 2: [Color(red: 0.80, green: 0.5, blue: 0.2), Color(red: 0.65, green: 0.4, blue: 0.15)]
        default: [.clear, .clear]
        }
    }

    private func deltaPercent(_ current: Int, _ previous: Int) -> (Int, Bool) {
        guard previous > 0 else { return current > 0 ? (100, true) : (0, true) }
        let pct = Int(((Double(current) - Double(previous)) / Double(previous) * 100).rounded())
        return (pct, pct >= 0)
    }

    private func weekDayShort(_ dateKey: String) -> String {
        guard let date = ReadingStatisticsService.date(from: dateKey) else { return "" }
        let wd = Calendar.current.component(.weekday, from: date)
        return ["日","一","二","三","四","五","六"][wd - 1]
    }

    // ━━━━━━━━━━━━━━━━━━━
    // MARK: - 格式化
    // ━━━━━━━━━━━━━━━━━━━

    private func fmt(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)秒" }
        let h = seconds / 3600; let m = (seconds % 3600) / 60
        return h > 0 ? "\(h)时\(m)分" : "\(m)分钟"
    }

    private func fmtLarge(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)秒" }
        let h = seconds / 3600; let m = (seconds % 3600) / 60
        return h > 0 ? String(format: "%d:%02d", h, m) : "\(m)分钟"
    }

    private func fmtChars(_ count: Int) -> String {
        count >= 10000 ? String(format: "%.1f万", Double(count) / 10000.0) : "\(count)字"
    }

}

// MARK: - 概览芯片

private struct OverviewChip: View {
    let icon: String; let label: String; let value: String; let color: Color
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [color, color.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 28, height: 28)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(value).font(.themed(.caption).bold().monospacedDigit())
                Text(label).font(.system(size: 9)).appThemeText(.secondary)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .glassStatCardStyle()
    }
}

// MARK: - 兼容视图

struct StatCard: View {
    let title: String; let value: String; let icon: String; let color: Color
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color).font(.title3)
                .frame(width: 30, height: 30).background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(value).font(.themed(.subheadline).bold())
                Text(title).font(.themed(.caption2)).appThemeText(.secondary)
            }; Spacer()
        }.padding(12).glassStatCardStyle()
    }
}

struct StatRow: View {
    let label: String; let value: String
    var body: some View { HStack { Text(label).appThemeText(.secondary); Spacer(); Text(value).fontWeight(.medium) } }
}

struct TransparentGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) { configuration.label.font(.themed(.headline)); configuration.content }.padding()
    }
}

extension View {
    @ViewBuilder
    func glassStatCardStyle() -> some View {
        modifier(AppThemeContentCardStyleModifier(defaultCornerRadius: AppThemeCardBackground.defaultCornerRadius, fallbackStyle: .stats))
    }
}

#Preview { ReadingStatsView().environmentObject(ReadingStatisticsService.shared) }
