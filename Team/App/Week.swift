import SwiftUI
import CsKit

/// Kalenderansicht: Wochenraster (Montag bis Sonntag, 7–19 Uhr) – im Querformat am iPad alle sieben Tage, sonst drei Tage.
struct WeekScreen: View {
    @Environment(Repo.self) private var repo
    @State private var monday = Time.calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date()
    @State private var r: Remote
    @State private var mine = FocusSettings.appointmentFilter == "meine"

    init() {
        let start = Time.calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date()
        _r = State(initialValue: Remote(Self.path(start)))
    }

    private static func path(_ monday: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        let end = Time.calendar.date(byAdding: .day, value: 7, to: monday) ?? monday
        return "/api/v1/termine?from=\(f.string(from: monday))&to=\(f.string(from: end))&limit=200"
    }

    private let hours = 7..<20
    private let hourHeight: CGFloat = 54

    var body: some View {
        GeometryReader { g in
            let days = g.size.width > g.size.height && g.size.width > 700 ? 7 : 3
            let rows = overlaid(r.rows).filter { ["confirmed", "done", "requested"].contains($0.str("status")) && (!mine || $0.int("assigned_to") == repo.session?.userId) }
            ScrollView {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 34)
                        ForEach(hours, id: \.self) { h in
                            Text("\(h):00").font(.caption2).foregroundStyle(.secondary).frame(width: 44, height: hourHeight, alignment: .topTrailing).padding(.trailing, 4)
                        }
                    }
                    ForEach(0..<days, id: \.self) { i in
                        let day = Time.calendar.date(byAdding: .day, value: i, to: monday) ?? monday
                        column(day, rows.filter { $0.time("start").map { Time.calendar.isDate($0, inSameDayAs: day) } ?? false },
                               width: (g.size.width - 48) / CGFloat(days))
                    }
                }
            }
        }
        .navigationTitle("Woche ab \(Fmt.day(monday))")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { shift(-7) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Vorige Woche").keyboardShortcut(.leftArrow, modifiers: .command)
                Button("Heute") { monday = Time.calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date(); Task { await r.show(Self.path(monday)) } }
                Button { shift(7) } label: { Image(systemName: "chevron.right") }.accessibilityLabel("Nächste Woche").keyboardShortcut(.rightArrow, modifiers: .command)
                Toggle(isOn: $mine) { Image(systemName: "person") }.accessibilityLabel("Nur eigene")
            }
        }
        .task(id: repo.version) { await r.load() }
        .refreshable { await r.load() }
    }

    private func shift(_ days: Int) {
        monday = Time.calendar.date(byAdding: .day, value: days, to: monday) ?? monday
        Task { await r.show(Self.path(monday)) }
    }

    private func column(_ day: Date, _ items: [JSON], width: CGFloat) -> some View {
        let today = Time.calendar.isDateInToday(day)
        return VStack(spacing: 0) {
            Text(Fmt.day(day)).font(.caption.weight(today ? .bold : .regular)).foregroundStyle(today ? Color.accentColor : .primary)
                .lineLimit(1).minimumScaleFactor(0.7).frame(height: 34)
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    ForEach(hours, id: \.self) { _ in Rectangle().fill(Color.secondary.opacity(0.12)).frame(height: 1).frame(maxHeight: .infinity, alignment: .top).frame(height: hourHeight) }
                }
                ForEach(items, id: \.rowId) { a in block(a, width: width) }
            }
            .frame(height: hourHeight * CGFloat(hours.count))
            .background(today ? Color.accentColor.opacity(0.05) : Color.clear)
        }
        .frame(width: width)
        .overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.15)).frame(width: 1) }
    }

    @ViewBuilder private func block(_ a: JSON, width: CGFloat) -> some View {
        if let s = a.time("start") {
            let c = Time.calendar
            let from = CGFloat(c.component(.hour, from: s) - hours.lowerBound) + CGFloat(c.component(.minute, from: s)) / 60
            let minutes = max(30, (a.time("end") ?? s.addingTimeInterval(3600)).timeIntervalSince(s) / 60)
            let color = a.running ? Color.green : statusColor(a.str("status"))
            NavLink(Screen.appointment(a.int("id"))) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(Fmt.time(s)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    Text(a.str("customer_name").isEmpty ? a.str("subject") : a.str("customer_name")).font(.caption.weight(.semibold)).lineLimit(2)
                    if minutes >= 60 { Text(a.str("subject")).font(.caption2).lineLimit(2).foregroundStyle(.secondary) }
                }
                .padding(4)
                .frame(width: width - 6, height: max(24, hourHeight * CGFloat(minutes) / 60 - 2), alignment: .topLeading)
                .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 3) }
            }
            .buttonStyle(.plain)
            .hoverEffect(.lift)
            .appointmentRow(a)
            .offset(x: 3, y: max(0, from) * hourHeight)
        }
    }
}

/// Dienstwagen als eigene Seite (aus „Mehr“ und am iPad).
struct VehicleScreen: View {
    var body: some View {
        List { VehicleCard() }.navigationTitle("Dienstwagen")
    }
}
