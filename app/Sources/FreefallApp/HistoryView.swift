import FreefallClient
import FreefallCore
import SwiftUI

/// 任务历史窗口（780 × 520，全简体中文）。
struct HistoryView: View {
    @ObservedObject var state: AppState
    @ViewState var selection: String?
    @ViewState var query = ""

    var filtered: [TaskRecord] {
        Self.filter(state.tasks, matching: query)
    }

    private static func searchTerm(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func filter(_ tasks: [TaskRecord], matching query: String) -> [TaskRecord] {
        let term = searchTerm(query)
        return term.isEmpty ? tasks : tasks.filter { $0.title.localizedCaseInsensitiveContains(term) }
    }

    var groups: [(String, [TaskRecord])] {
        let cal = Calendar.current
        var today: [TaskRecord] = [], yesterday: [TaskRecord] = [], earlier: [TaskRecord] = []
        for t in filtered {
            if cal.isDateInToday(t.started) { today.append(t) } else if cal.isDateInYesterday(t.started) { yesterday.append(t) } else { earlier.append(t) }
        }
        return [("今天", today), ("昨天", yesterday), ("更早", earlier)].filter { !$0.1.isEmpty }
    }

    static func detailTask(from tasks: [TaskRecord], matching query: String, selection: String?) -> TaskRecord? {
        let visible = filter(tasks, matching: query)
        return visible.first { $0.id == selection } ?? visible.first { $0.state != "active" } ?? visible.first
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(groups, id: \.0) { g in
                    Section(g.0) {
                        ForEach(g.1) { t in row(t).tag(t.id) }
                    }
                }
            }
            .searchable(text: $query, placement: .sidebar, prompt: "搜索任务")
            .navigationSplitViewColumnWidth(230)
        } detail: {
            if let t = Self.detailTask(from: state.tasks, matching: query, selection: selection) {
                detail(t)
            } else {
                Text(Self.searchTerm(query).isEmpty ? "暂无任务记录" : "未找到匹配任务").font(T.body).foregroundStyle(P.ink2)
            }
        }
        .tint(P.canopy)
        .frame(width: 780, height: 520)
        .onAppear {
            if selection == nil { selection = Self.detailTask(from: state.tasks, matching: query, selection: nil)?.id }
        }
    }

    func row(_ t: TaskRecord) -> some View {
        HStack(spacing: 8) {
            StepGlyph(status: t.state == "active" ? .active : t.landed ? .done : .failed)
            VStack(alignment: .leading, spacing: 1) {
                Text(t.title).font(T.body).lineLimit(1)
                Text(t.started.formatted(date: .omitted, time: .shortened)).font(T.caption).foregroundStyle(P.ink3)
            }
            Spacer()
            Text(YituoCopy.duration(t.duration)).font(T.mono.monospacedDigit()).foregroundStyle(P.ink3)
        }
        .frame(height: 34)
        .accessibilityElement(children: .combine)
    }

    func detail(_ t: TaskRecord) -> some View {
        let scale = max(1, t.steps.map(\.totalMs).max() ?? 1)
        let waited = t.steps.compactMap(\.waitedMs).reduce(0, +)
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t.title).font(T.title).foregroundStyle(P.ink)
                    Text(meta(t, waited: waited)).font(T.caption).foregroundStyle(P.ink2)
                }
                if !t.notes.isEmpty {
                    Text(t.notes.joined(separator: " ")).font(T.body).foregroundStyle(P.ink2)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(P.surfaceSunken))
                }
                legend
                VStack(spacing: 0) {
                    ForEach(Array(t.steps.enumerated()), id: \.1.id) { i, s in
                        actionRow(i + 1, s, scale: scale)
                        if i < t.steps.count - 1 { Divider().overlay(P.hairline) }
                    }
                }
                HStack(spacing: 8) {
                    Button("演练重放") {
                        state.mode = .dryRun
                        state.ask(t.title, replay: true)
                    }.buttonStyle(SecondaryButton())
                    Button("复制日志") {
                        let log = t.steps.map { "\($0.line)\t\(String(format: "%.2f s", $0.totalMs / 1000))" }.joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(log, forType: .string)
                    }.buttonStyle(SecondaryButton())
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(P.surface)
    }

    func meta(_ t: TaskRecord, waited: Double) -> String {
        let cal = Calendar.current
        let day = cal.isDateInToday(t.started) ? "今天" : cal.isDateInYesterday(t.started) ? "昨天"
            : t.started.formatted(.dateTime.month().day())
        let modeName = InputMode(rawValue: t.mode).map(YituoCopy.modeTitle) ?? t.mode
        var s = "\(day) \(t.started.formatted(date: .omitted, time: .shortened)) · \(modeName) · \(t.steps.count) 步 · \(String(format: "%.1f 秒", t.duration))"
        if waited > 0 { s += "（含确认等待 \(String(format: "%.1f 秒", waited / 1000))）" }
        return s
    }

    static let clocks: [(String, Color, KeyPath<Step, Double?>)] = [
        ("截屏", Color(nsColor: NSColor(hex: 0x6B8CAE)), \.see),
        ("传输", Color(nsColor: NSColor(hex: 0x8B7EC8)), \.send),
        ("规划", P.canopy, \.think),
        ("执行", Color(nsColor: NSColor(hex: 0xD97736)), \.act),
        ("响应", Color(nsColor: NSColor(hex: 0x4EA37F)), \.app),
        ("核验", Color(nsColor: NSColor(hex: 0x5B9BD5)), \.check),
    ]

    var legend: some View {
        HStack(spacing: 12) {
            ForEach(Self.clocks, id: \.0) { item in
                HStack(spacing: 4) {
                    Circle().fill(item.1).frame(width: 7, height: 7)
                    Text(item.0).font(T.caption).foregroundStyle(P.ink3)
                }
            }
        }
    }

    func actionRow(_ index: Int, _ s: Step, scale: Double) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("\(index)").font(T.mono).foregroundStyle(P.ink3).frame(width: 20, alignment: .trailing)
                Text(s.text).font(T.body).foregroundStyle(P.ink)
                Spacer()
                Text(String(format: "%.2f 秒", s.totalMs / 1000)).font(T.mono.monospacedDigit()).foregroundStyle(P.ink2)
            }
            GeometryReader { g in
                HStack(spacing: 1) {
                    ForEach(Self.clocks, id: \.0) { item in
                        if let v = s[keyPath: item.2], v > 0 {
                            RoundedRectangle(cornerRadius: 2).fill(item.1)
                                .frame(width: max(2, g.size.width * CGFloat(v / scale)))
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 5)
            .padding(.leading, 28)
        }
        .padding(.vertical, 8)
    }
}
