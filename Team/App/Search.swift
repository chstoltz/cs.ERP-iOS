import SwiftUI
import CsKit

/// Suche über Kunden, Termine, Tickets, Belege und IT (Lupe unter „Einsatz“).
struct SearchScreen: View {
    @State private var q = ""
    @State private var query = ""
    @State private var r = Remote(nil)

    var body: some View {
        Page("Suche", [r]) {
            if query.count < 2 {
                Muted("Mindestens zwei Zeichen eingeben.")
            } else if r.json != nil && r.rows.isEmpty {
                Muted("Nichts gefunden.")
            }
            ForEach(Array(r.rows.enumerated()), id: \.offset) { _, h in
                NavLink(Self.screen(h)) {
                    Label {
                        VStack(alignment: .leading) {
                            Text(h.str("title"))
                            Muted([Self.label(h), h.str("sub")].filter { !$0.isEmpty }.joined(separator: " · "))
                        }
                    } icon: { Image(systemName: Self.icon(h)) }
                }
            }
        }
        .searchable(text: $q, placement: .navigationBarDrawer(displayMode: .always), prompt: "Kund:in, Termin, Ticket, Gerät …")
        .settle(q, into: $query)
        .task(id: query) {
            let t = query.trimmingCharacters(in: .whitespaces)
            await r.show(t.count >= 2 ? "/api/v1/suche?q=" + Url.enc(t) : nil)
        }
    }

    private static func label(_ h: JSON) -> String {
        switch h.str("kind") {
        case "kunde": "Kund:in"
        case "termin": "Termin"
        case "ticket": "Ticket"
        case "beleg": "Beleg"
        default: ""
        }
    }

    private static func icon(_ h: JSON) -> String {
        switch h.str("kind") {
        case "kunde": "building.2"
        case "termin": "calendar"
        case "ticket": "ticket"
        case "beleg": "doc.text"
        default: areaIcon(h.str("area"))
        }
    }

    private static func screen(_ h: JSON) -> Screen {
        let id = h.int("id")
        switch h.str("kind") {
        case "kunde": return .customer(id)
        case "termin": return .appointment(id)
        case "ticket": return .ticket(id)
        case "beleg": return .document(id)
        default: return .sheet(h.str("area"), id)
        }
    }
}
