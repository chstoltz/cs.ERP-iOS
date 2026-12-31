import SwiftUI
import CsKit

struct PortalTickets: View {
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav
    @State private var r = Remote("/api/v1/portal/tickets")

    var body: some View {
        Page("Anfragen", [r]) {
            if repo.session?.writes("portal") == true {
                BusyButton(title: "Neue Anfrage", icon: "plus") { nav.go(.portalTicketNew) }
            }
            if r.json != nil && r.rows.isEmpty { Muted("Noch keine Anfragen.") }
            ForEach(r.rows, id: \.rowId) { t in NavLink(Screen.portalTicket(t.rowId)) { TicketCard(t: t, customer: true) } }
        }
    }
}

struct PortalTicketScreen: View {
    let id: Int
    @Environment(Repo.self) private var repo
    @State private var r: Remote
    @State private var text = ""
    @State private var files: [URL] = []
    @State private var busy = false

    init(id: Int) {
        self.id = id
        _r = State(initialValue: Remote("/api/v1/portal/tickets/\(id)"))
    }

    var body: some View {
        let t = r.data
        Page(t?.str("subject") ?? "Anfrage", [r]) {
            if let t {
                HStack { Muted(t.str("number")); Spacer(); TicketStatus(t: t, customer: true) }
                Section("Verlauf") {
                    ForEach(t.list("messages"), id: \.rowId) { m in
                        Message(m: m, own: m.str("from") == "customer", internalNote: false,
                                author: m.str("author").isEmpty ? (repo.session?.company.str("name") ?? "") : m.str("author"))
                    }
                }
                if repo.session?.writes("portal") == true {
                    Section("Antworten") {
                        TextField("Nachricht", text: $text, axis: .vertical).lineLimit(4...12)
                        AttachmentPicker(files: $files)
                        BusyButton(title: "Senden", icon: "paperplane", busy: busy) {
                            let body = json(("body", .string(text.trimmingCharacters(in: .whitespacesAndNewlines))))
                            let attached = files
                            perform($busy) {
                                if report(await repo.send("POST", "/api/v1/portal/tickets/\(id)/antworten", body: body, title: "Antwort: \(t.str("subject"))", ref: "ticket:\(id)", files: attached),
                                          "Antwort gesendet.") { text = ""; files = [] }
                            }
                        }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }
}

struct PortalTicketForm: View {
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav
    @State private var subject = ""
    @State private var text = ""
    @State private var files: [URL] = []
    @State private var busy = false

    var body: some View {
        Form {
            Section {
                TextField("Worum geht es?", text: $subject)
                TextField("Beschreibung", text: $text, axis: .vertical).lineLimit(5...12)
            } footer: { Text("Was passiert genau, seit wann, an welchem Gerät?") }
            Section("Anhänge") { AttachmentPicker(files: $files) }
            BusyButton(title: "Anfrage senden", icon: "paperplane", busy: busy) {
                let body = json(("subject", .string(subject.trimmingCharacters(in: .whitespaces))), ("body", .string(text.trimmingCharacters(in: .whitespacesAndNewlines))))
                let attached = files
                perform($busy) {
                    let sent = await repo.send("POST", "/api/v1/portal/tickets", body: body, title: "Neue Anfrage: \(subject)", files: attached)
                    if report(sent, "Anfrage gesendet.") {
                        if case .done(let d) = sent, let id = d?.int("id"), id > 0 { nav.replace(.portalTicket(id)) } else { nav.back() }
                    }
                }
            }
            .disabled(subject.trimmingCharacters(in: .whitespaces).isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .navigationTitle("Neue Anfrage")
    }
}
