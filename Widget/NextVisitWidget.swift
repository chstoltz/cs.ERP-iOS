import SwiftUI
import WidgetKit
#if !KUNDEN
import AppIntents
#endif
import CsKit

#if KUNDEN
private let widgetTitle = "Nächster Termin"
#else
private let widgetTitle = "Nächster Einsatz"
#endif

/// Widget „Nächster Einsatz“ bzw. für Kund:innen „Nächster Termin“: liest, was die App im gemeinsamen Schlüsselbund ablegt (kein eigener Netzabruf, kein Token).
struct VisitEntry: TimelineEntry {
    let date: Date
    let visit: NextVisit?
    let signedIn: Bool
}

struct VisitProvider: TimelineProvider {
    private func load() -> (list: [NextVisit], signedIn: Bool) {
        let raw = Keychain.readShared(service: AppIds.widgetService, account: "naechste", group: AppIds.widgetGroup) ?? ""
        return (NextVisit.decode(raw), !raw.isEmpty)
    }

    func placeholder(in context: Context) -> VisitEntry {
        VisitEntry(date: Date(), visit: NextVisit(id: 0, start: Date().addingTimeInterval(3600), end: Date().addingTimeInterval(7200), checkin: nil,
                                                  subject: "Server tauschen", place: "Kanzlei Sonnenschein · Weg 1"), signedIn: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (VisitEntry) -> Void) {
        let (list, signedIn) = load()
        completion(context.isPreview && list.isEmpty ? placeholder(in: context) : VisitEntry(date: Date(), visit: NextVisit.current(list, at: Date()), signedIn: signedIn))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<VisitEntry>) -> Void) {
        let (list, signedIn) = load()
        let now = Date()
        // Ein Eintrag jetzt und je einer zum Ende jedes Termins: dann rückt der nächste nach
        var dates = [now] + list.compactMap(\.until).filter { $0 > now }
        dates = Array(Set(dates)).sorted()
        let entries = dates.map { VisitEntry(date: $0, visit: NextVisit.current(list, at: $0), signedIn: signedIn) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(3 * 3600))))
    }
}

struct NextVisitView: View {
    let entry: VisitEntry
    @Environment(\.widgetFamily) private var family

    private func when(_ v: NextVisit) -> String {
        if let c = v.checkin { return "Läuft seit \(Fmt.time(c))" }
        guard let s = v.start else { return "" }
        let cal = Calendar.current
        let day = cal.isDateInToday(s) ? "Heute" : cal.isDateInTomorrow(s) ? "Morgen" : Fmt.day(s)
        return "\(day), \(Fmt.range(s, v.end))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(widgetTitle).font(.caption2.weight(.bold)).textCase(.uppercase).foregroundStyle(Color(red: 0.008, green: 0.604, blue: 0.91))
            if let v = entry.visit {
                Text(when(v)).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                Text(v.subject).font(.subheadline).lineLimit(family == .systemSmall ? 2 : 1)
                if !v.place.isEmpty { Text(v.place).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                #if !KUNDEN
                // Interaktiv (iOS 17): ohne die App zu öffnen
                if family == .systemMedium {
                    HStack {
                        if v.checkin == nil {
                            Button(intent: CheckInIntent()) { Label("Einchecken", systemImage: "play.fill") }
                            Button(intent: LateIntent(minutes: 15)) { Label("15 Min. später", systemImage: "hourglass") }
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                }
                #endif
            } else {
                Text(entry.signedIn ? "Keine Termine" : AppIds.name).font(.headline)
                Text(entry.signedIn ? "In den nächsten Tagen steht nichts an." : "Bitte in der App anmelden.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .containerBackground(.background, for: .widget)
        .widgetURL(URL(string: "\(AppIds.scheme):///termine" + (entry.visit.map { "/\($0.id)" } ?? "")))
    }
}

@main
struct CsErpWidgets: WidgetBundle {
    var body: some Widget {
        NextVisitWidget()
        #if !KUNDEN
        VisitLiveActivity()
        if #available(iOS 18.0, *) { LateControl() }
        #endif
    }
}

struct NextVisitWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: AppIds.bundle + ".naechster-einsatz", provider: VisitProvider()) { NextVisitView(entry: $0) }
            .configurationDisplayName(widgetTitle)
            .description("Zeigt den nächsten Termin; antippen öffnet ihn.")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}
