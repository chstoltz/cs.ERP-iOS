import SwiftUI
import WidgetKit
import CsKit

/// Komplikationen und Smart Stack auf der Apple Watch: nächster Einsatz bzw. Dauer des laufenden; liest nur, was die Uhr-App ablegt.
struct WatchEntry: TimelineEntry {
    let date: Date
    let visit: NextVisit?
    let signedIn: Bool
    var relevance: TimelineEntryRelevance?
}

struct WatchProvider: TimelineProvider {
    private func load() -> ([NextVisit], Bool) {
        let raw = Keychain.readShared(service: AppIds.widgetService, account: "naechste", group: AppIds.widgetGroup) ?? ""
        return (NextVisit.decode(raw), !raw.isEmpty)
    }

    func placeholder(in context: Context) -> WatchEntry {
        WatchEntry(date: Date(), visit: NextVisit(id: 0, start: Date().addingTimeInterval(1800), end: nil, checkin: nil, subject: "Server tauschen", place: "Kanzlei"), signedIn: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (WatchEntry) -> Void) {
        let (list, on) = load()
        completion(WatchEntry(date: Date(), visit: NextVisit.current(list, at: Date()), signedIn: on))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WatchEntry>) -> Void) {
        let (list, on) = load()
        let now = Date()
        var dates = [now] + list.compactMap(\.until).filter { $0 > now } + list.compactMap(\.start).map { $0.addingTimeInterval(-3600) }.filter { $0 > now }
        dates = Array(Set(dates)).sorted()
        let entries = dates.map { d -> WatchEntry in
            let v = NextVisit.current(list, at: d)
            // Smart Stack: eine Stunde vor Beginn und während des Einsatzes weit oben
            let soon = v.map { $0.checkin != nil || ($0.start.map { $0.timeIntervalSince(d) < 3600 } ?? false) } ?? false
            return WatchEntry(date: d, visit: v, signedIn: on, relevance: TimelineEntryRelevance(score: soon ? 80 : 5, duration: 3600))
        }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(2 * 3600))))
    }
}

struct WatchComplicationView: View {
    let entry: WatchEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular:
            if let v = entry.visit, let c = v.checkin {
                VStack(spacing: 0) { Image(systemName: "play.fill").font(.caption2); Text(c, style: .timer).font(.caption2.monospacedDigit()).minimumScaleFactor(0.5) }
            } else if let s = entry.visit?.start {
                VStack(spacing: 0) { Image(systemName: "car.side").font(.caption2); Text(Fmt.time(s)).font(.caption.monospacedDigit()).minimumScaleFactor(0.6) }
            } else {
                Image(systemName: "checkmark.circle")
            }
        case .accessoryInline:
            if let v = entry.visit { Text(v.checkin != nil ? "Läuft: \(v.subject)" : "\(v.start.map { Fmt.time($0) } ?? "") \(v.subject)") }
            else { Text(entry.signedIn ? "Keine Termine" : AppIds.name) }
        default:
            VStack(alignment: .leading, spacing: 1) {
                if let v = entry.visit {
                    if let c = v.checkin {
                        Text("Läuft seit \(Fmt.time(c))").font(.caption2).foregroundStyle(.green)
                        Text(c, style: .timer).font(.headline.monospacedDigit())
                    } else if let s = v.start {
                        Text((Calendar.current.isDateInToday(s) ? "" : Fmt.day(s) + ", ") + Fmt.range(s, v.end)).font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(v.subject).font(.headline).lineLimit(1)
                    if !v.place.isEmpty { Text(v.place).font(.caption2).lineLimit(1).foregroundStyle(.secondary) }
                } else {
                    Text(entry.signedIn ? "Keine Termine" : AppIds.name).font(.headline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

@main
struct WatchComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: AppIds.bundle + ".uhr", provider: WatchProvider()) { e in
            WatchComplicationView(entry: e).containerBackground(.fill.tertiary, for: .widget).widgetURL(URL(string: AppIds.scheme + "watch://"))
        }
        #if KUNDEN
        .configurationDisplayName("Nächster Termin")
        .description("Zeigt Ihren nächsten Termin.")
        #else
        .configurationDisplayName("Nächster Einsatz")
        .description("Nächster Termin bzw. Dauer des laufenden Einsatzes.")
        #endif
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}
