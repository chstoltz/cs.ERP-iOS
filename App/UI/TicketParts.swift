import SwiftUI
import CsKit

struct TicketCard: View {
    let t: JSON
    var customer = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Muted(t.str("number") + " · " + Fmt.stamp(t.time("updated_at")))
                Spacer()
                if t.str("priority") == "high" { Badge(text: "Dringend", color: .red) }
                TicketStatus(t: t, customer: customer)
            }
            Text(t.str("subject")).font(.headline)
            if !customer { Muted([t.str("customer_name"), t.str("assigned_name")].filter { !$0.isEmpty }.joined(separator: " · ")) }
        }
        .padding(.vertical, 2)
    }
}

struct TicketStatus: View {
    let t: JSON
    let customer: Bool
    var body: some View {
        let s = t.str("status")
        Badge(text: customer && s == "pending" ? "Ihre Antwort fehlt" : Labels.ticket(s), color: s == "closed" ? .green : statusColor(s))
    }
}

/// Verlauf wie ein Chat; eigene Seite rechts, interne Notizen gelb.
struct Message: View {
    let m: JSON
    let own: Bool
    let internalNote: Bool
    let author: String

    var body: some View {
        HStack {
            if own { Spacer(minLength: 36) }
            VStack(alignment: .leading, spacing: 5) {
                Text(([author + (internalNote ? " (intern)" : ""), Fmt.stamp(m.time("created_at"))] + (m.int("minutes") > 0 ? [Fmt.minutes(m.int("minutes"))] : []))
                    .joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                Text(m.str("body")).textSelection(.enabled)
                ForEach(m.list("attachments"), id: \.self) { a in
                    FileButton(title: "\(a.str("name")) (\(Fmt.size(a.int("size"))))", path: a.str("url"), name: a.str("name"))
                        .buttonStyle(.borderless)
                }
            }
            .padding(12)
            .background(internalNote ? Color.yellow.opacity(0.18) : own ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            if !own { Spacer(minLength: 36) }
        }
        .listRowSeparator(.hidden)
    }
}
