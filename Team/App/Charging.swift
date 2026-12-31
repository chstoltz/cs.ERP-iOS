import SwiftUI
import EventKit
import EventKitUI
import CsKit

/// Ladesäulen am Einsatzort: aufklappbar bei jedem eigenen Vor-Ort-Termin, bei niedrigem Akku gleich offen (wie in cs.ERP (Android)).
struct ChargingStations: View {
    let a: JSON
    @State private var r: Remote
    @State private var open: Bool?

    init(a: JSON) {
        self.a = a
        _r = State(initialValue: Remote("/api/v1/termine/\(a.int("id"))/ladesaeule"))
    }

    var body: some View {
        Group {
            if let hint = r.data?.obj("hint"), !hint.list("stationen").isEmpty {
                let urgent = Charging.urgent(hint)
                let stations = hint.list("stationen")
                DisclosureGroup(isExpanded: Binding(get: { open ?? urgent }, set: { open = $0 })) {
                    if !hint.str("grund").isEmpty { Muted(hint.str("grund")) }
                    ForEach(Array(stations.prefix(6).enumerated()), id: \.offset) { _, st in
                        Button {
                            Open.navigate(lat: st.dbl("lat") ?? 0, lon: st.dbl("lon") ?? 0, label: "Ladesäule " + Charging.label(st))
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(Charging.label(st).isEmpty ? "Ladesäule" : Charging.label(st)).font(.subheadline).foregroundStyle(.primary)
                                    Text(Charging.details(st)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "arrow.triangle.turn.up.right.circle.fill").foregroundStyle(Color.accentColor)
                            }
                        }
                        .buttonStyle(.plain)
                        .hoverEffect()
                    }
                } label: {
                    Label("Ladesäulen am Einsatzort (\(stations.count))" + (hint.dbl("soc").map { " · Akku \(Int($0)) %" } ?? ""), systemImage: "ev.plug.dc.ccs2")
                        .font(.footnote.weight(.medium)).foregroundStyle(urgent ? Color.orange : Color.secondary)
                }
            }
        }
        .task { await r.load() }
    }
}

/// Termin in den Kalender des Geräts übernehmen (Apple-Dialog, nichts ohne Bestätigung).
struct CalendarSheet: UIViewControllerRepresentable {
    let a: JSON
    @Binding var shown: Bool

    final class Coordinator: NSObject, EKEventEditViewDelegate {
        let parent: CalendarSheet
        init(_ p: CalendarSheet) { parent = p }
        func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) {
            parent.shown = false
            if action == .saved { Task { @MainActor in say("Im Kalender eingetragen.") } }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let store = EKEventStore()
        let event = EKEvent(eventStore: store)
        event.title = [a.str("subject"), a.str("customer_name")].filter { !$0.isEmpty }.joined(separator: " – ")
        event.startDate = a.time("start") ?? Date()
        event.endDate = a.time("end") ?? event.startDate.addingTimeInterval(3600)
        event.location = a.str("location")
        let c = EKEventEditViewController()
        c.eventStore = store                      // iOS 17: ohne Kalenderzugriff, nur dieser eine Eintrag nach Bestätigung
        c.event = event
        c.editViewDelegate = context.coordinator
        return c
    }

    func updateUIViewController(_ c: EKEventEditViewController, context: Context) {}
}
