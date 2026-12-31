import SwiftUI
import CsKit

struct StaffTickets: View {
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav
    @State private var filter = "aktiv"
    @State private var q = ""
    @State private var search = ""
    @State private var limit = 50
    @State private var r = Remote("/api/v1/tickets?status=active&limit=200")
    @State private var fallback = Remote(nil)

    private var path: String {
        let closed = filter == "closed"
        guard search.count >= 2 || closed else { return "/api/v1/tickets?status=active&limit=200" }
        return "/api/v1/tickets?status=\(closed ? "closed" : "active")&q=\(Url.enc(search))&limit=\(closed ? min(limit, 200) : 200)"
    }

    var body: some View {
        let searching = search.count >= 2
        // Ohne Netz in der zwischengespeicherten Liste suchen
        let base = r.json == nil && searching ? fallback.rows.filter { ($0.str("number") + $0.str("subject") + $0.str("customer_name")).localizedCaseInsensitiveContains(search) } : r.rows
        let rows = base.filter { filter != "meine" || $0.int("assigned_to") == repo.session?.userId }
        Page("Tickets", [r]) {
            Picker("Filter", selection: $filter) {
                Text("Offen").tag("aktiv")
                Text("Meine").tag("meine")
                Text("Erledigt").tag("closed")
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            if rows.isEmpty && !r.loading { Muted("Keine Tickets.") }
            ForEach(rows, id: \.rowId) { t in NavLink(Screen.ticket(t.rowId)) { TicketCard(t: t) }.ticketRow(t) }
            if r.more && filter == "closed" && limit < 200 { Button("Mehr laden") { limit += 50 } }
        } actions: {
            if repo.session?.writes("tickets") == true { NavLink(Screen.ticketNew(nil), icon: true) { Image(systemName: "plus") }.accessibilityLabel("Neues Ticket") }
        }
        .searchable(text: $q, prompt: "Suchen")
        .settle(q, into: $search)
        .onChange(of: filter) { _, _ in limit = 50 }
        .follow(r, path)
        .follow(fallback, searching && filter != "closed" ? "/api/v1/tickets?status=active&limit=200" : nil)
        .onChange(of: rows.map(\.rowId), initial: true) { _, ids in nav.visible["tickets"] = ids.map { .ticket($0) } }
    }
}

/// Wischen (links schließen mit Rückfrage, rechts mir zuweisen) und Kontextmenü für ein Ticket in der Liste.
struct TicketRow: ViewModifier {
    let t: JSON
    @Environment(Repo.self) private var repo
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var windows
    @State private var close = false

    private func patch(_ body: JSON, _ done: String) {
        let id = t.int("id")
        perform { report(await repo.send("PATCH", "/api/v1/tickets/\(id)", body: body, title: "Ticket \(t.str("number"))"), done) }
    }

    func body(content: Content) -> some View {
        let open = repo.session?.writes("tickets") == true && t.str("status") != "closed"
        let me = repo.session?.userId ?? 0
        content
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if open { Button { close = true } label: { Label("Schließen", systemImage: "checkmark.circle") }.tint(.green) }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if open && t.int("assigned_to") != me {
                    Button { patch(["assigned_to": .number(Double(me))], "Ihnen zugewiesen.") } label: { Label("Mir zuweisen", systemImage: "person.crop.circle.badge.checkmark") }.tint(.accentColor)
                }
            }
            .contextMenu {
                if !t.str("customer_phone").isEmpty { Button("Anrufen", systemImage: "phone") { Open.dial(t.str("customer_phone")) } }
                ShareLink(item: [t.str("number"), t.str("subject"), t.str("customer_name")].filter { !$0.isEmpty }.joined(separator: " – ")) { Label("Teilen", systemImage: "square.and.arrow.up") }
                if windows { Button("In neuem Fenster öffnen", systemImage: "macwindow.badge.plus") { openWindow(value: Screen.ticket(t.int("id"))) } }
            } preview: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(t.str("number")).font(.caption).foregroundStyle(.secondary)
                    Text(t.str("subject")).font(.headline)
                    Muted(t.str("customer_name"))
                    if !t.str("last_message").isEmpty { Text(t.str("last_message")).font(.footnote).lineLimit(8) }
                }
                .padding().frame(width: 320, alignment: .leading)
            }
            .confirmationDialog("Ticket \(t.str("number")) schließen?", isPresented: $close, titleVisibility: .visible) {
                Button("Schließen") { patch(["status": "closed"], "Ticket geschlossen.") }
                Button("Abbrechen", role: .cancel) {}
            }
    }
}

extension View {
    func ticketRow(_ t: JSON) -> some View { modifier(TicketRow(t: t)) }
}

struct CustomerTicketsScreen: View {
    let customer: Pick
    @Environment(Repo.self) private var repo
    @State private var r: Remote

    init(customer: Pick) {
        self.customer = customer
        _r = State(initialValue: Remote("/api/v1/tickets?customer_id=\(customer.id)&limit=200"))
    }

    var body: some View {
        Page("Tickets: \(customer.name)", [r]) {
            if r.json != nil && r.rows.isEmpty { Muted("Keine Tickets.") }
            ForEach(r.rows, id: \.rowId) { t in NavLink(Screen.ticket(t.rowId)) { TicketCard(t: t) } }
        } actions: {
            if repo.session?.writes("tickets") == true { NavLink(Screen.ticketNew(customer), icon: true) { Image(systemName: "plus") }.accessibilityLabel("Neues Ticket") }
        }
    }
}

struct TicketScreen: View {
    let id: Int
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav
    @State private var r: Remote
    @State private var staff = Remote(nil)
    @State private var body_ = ""
    @State private var internalNote = false
    @State private var mail = true
    @State private var files: [URL] = []
    @State private var busy = false
    @State private var minutes = ""
    @State private var opened = Date()

    init(id: Int) {
        self.id = id
        _r = State(initialValue: Remote("/api/v1/tickets/\(id)"))
    }

    private func change(_ field: String, _ value: JSON, _ t: JSON) {
        perform($busy) { report(await repo.send("PATCH", "/api/v1/tickets/\(id)", body: [field: value], title: "Ticket \(t.str("number"))"), "Gespeichert.") }
    }

    private func binding(_ t: JSON, _ field: String, number: Bool = false) -> Binding<String> {
        Binding(get: { t.str(field) }, set: { v in
            guard v != t.str(field) else { return }
            change(field, number ? (Int(v).map { .number(Double($0)) } ?? .null) : .string(v), t)
        })
    }

    var body: some View {
        let s = repo.session
        let write = s?.writes("tickets") == true
        let t = r.data
        Page(t?.str("subject") ?? "Ticket", [r]) {
            if let t {
                Section {
                    HStack { Muted(t.str("number")); Spacer(); TicketStatus(t: t, customer: false) }
                    if s?.reads("kunden") == true && t.int("customer_id") > 0 {
                        NavLink(Screen.customer(t.int("customer_id"))) { Value("Kund:in", t.str("customer_name")) }
                    } else {
                        Value("Kund:in", t.str("customer_name"))
                    }
                    if write {
                        Select("Status", ["open", "pending", "closed"].map { JsonOption($0, Labels.ticket($0)) }, binding(t, "status"))
                        Select("Priorität", ["low", "normal", "high"].map { JsonOption($0, Labels.priority($0)) }, binding(t, "priority"))
                        if !staff.rows.isEmpty {
                            Select("Zuständig", [JsonOption("", "–")] + staff.rows.map { JsonOption($0.str("id"), $0.str("name")) }, binding(t, "assigned_to", number: true))
                        }
                    } else {
                        Value("Priorität", Labels.priority(t.str("priority")))
                        Value("Zuständig", t.str("assigned_name"))
                    }
                }
                Section("Verlauf") {
                    ForEach(t.list("messages"), id: \.rowId) { m in
                        Message(m: m, own: m.str("author_role") != "kunde", internalNote: m.bool("internal"), author: m.str("author").isEmpty ? "cs.ERP" : m.str("author"))
                    }
                }
                if write {
                    Section(internalNote ? "Interne Notiz" : "Antworten") {
                        TextField(internalNote ? "Notiz" : "Nachricht", text: $body_, axis: .vertical).lineLimit(4...12)
                        AttachmentPicker(files: $files)
                        if UIDevice.current.userInterfaceIdiom == .pad {
                            NavLink(Screen.sketch(ticket: id)) { Label("Handschriftliche Notiz (Apple Pencil)", systemImage: "pencil.tip.crop.circle") }
                        }
                        Toggle(isOn: $internalNote) { VStack(alignment: .leading) { Text("Interne Notiz"); Muted("Auf Kundenseite nicht sichtbar") } }
                        if !internalNote { Toggle("Auch per E-Mail senden", isOn: $mail) }
                        TimelineView(.periodic(from: opened, by: 30)) { ctx in
                            let elapsed = Int(ctx.date.timeIntervalSince(opened) / 60)
                            HStack {
                                TextField("Arbeitszeit (Minuten)", text: $minutes).keyboardType(.numberPad)
                                    .onChange(of: minutes) { _, v in let d = String(v.filter(\.isNumber).prefix(4)); if d != v { minutes = d } }
                                if elapsed > 0 {
                                    Button("\(Fmt.minutes(elapsed)) seit Öffnen") { minutes = "\(elapsed)" }.buttonStyle(.bordered).font(.footnote)
                                }
                            }
                        }
                        Picker("Schnell", selection: $minutes) {
                            Text("–").tag("")
                            ForEach(["5", "15", "30", "60"], id: \.self) { Text(Fmt.minutes(Int($0)!)).tag($0) }
                            if !["", "5", "15", "30", "60"].contains(minutes) { Text(minutes).tag(minutes) }
                        }
                        .pickerStyle(.segmented)
                        Muted("Für die Abrechnung; nur Zeit ohne Text wird eine interne Notiz.")
                        let mins = Int(minutes) ?? 0
                        let empty = body_.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        BusyButton(title: internalNote || (empty && mins > 0) ? "Notiz speichern" : "Antwort senden", icon: "paperplane", busy: busy) {
                            var body = json(("body", .string(body_.trimmingCharacters(in: .whitespacesAndNewlines))), ("internal", .bool(internalNote || empty)), ("send_mail", .bool(mail)))
                            if mins > 0 { body["minutes"] = .number(Double(mins)) }
                            let attached = files
                            perform($busy) {
                                let sent = await repo.send("POST", "/api/v1/tickets/\(id)/antworten", body: body, title: "Antwort: \(t.str("subject"))", ref: "ticket:\(id)", files: attached)
                                var mailError = ""
                                if case .done(let d) = sent { mailError = d?.str("mail_error") ?? "" }
                                if report(sent, mailError.isEmpty ? "Gespeichert." : "Gespeichert, aber ohne E-Mail: \(mailError)") { body_ = ""; files = []; minutes = "" }
                            }
                        }
                        .disabled(empty && mins == 0)
                    }
                }
            }
        }
        .follow(staff, write && s?.reads("termine") == true ? "/api/v1/mitarbeiter" : nil)
        // iPad: Dateien aus anderen Apps auf das Ticket ziehen – sie kommen als Anhang zur nächsten Antwort
        .dropDestination(for: URL.self) { urls, _ in
            guard write else { return false }
            let limit = s?.maxFileBytes ?? 10_000_000
            do { for u in urls.prefix(10) { files.append(try Attach.file(u, maxBytes: limit)) } } catch { say(error.localizedDescription); return false }
            say(urls.count == 1 ? "Als Anhang übernommen." : "\(min(urls.count, 10)) Anhänge übernommen.")
            return true
        }
    }
}

struct TicketForm: View {
    let preset: Pick?
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav
    @State private var customer: Pick?
    @State private var subject = ""
    @State private var text = ""
    @State private var priority = "normal"
    @State private var noBilling = false
    @State private var files: [URL] = []
    @State private var busy = false

    init(preset: Pick?) {
        self.preset = preset
        _customer = State(initialValue: preset)
    }

    var body: some View {
        Form {
            if repo.session?.reads("kunden") == true { CustomerPicker(pick: $customer) }
            Section {
                TextField("Betreff", text: $subject)
                TextField("Beschreibung", text: $text, axis: .vertical).lineLimit(5...12)
                Select("Priorität", ["low", "normal", "high"].map { JsonOption($0, Labels.priority($0)) }, $priority)
                if repo.session?.reads("kunden") == true && customer != nil {
                    Toggle(isOn: $noBilling) { VStack(alignment: .leading) { Text("Nicht berechnen"); Muted("Kostenlos, erscheint nicht in der Abrechnung") } }
                }
            }
            Section("Anhänge") { AttachmentPicker(files: $files) }
            BusyButton(title: "Ticket anlegen", icon: "checkmark", busy: busy) {
                let body = json(("subject", .string(subject.trimmingCharacters(in: .whitespaces))), ("body", .string(text.trimmingCharacters(in: .whitespacesAndNewlines))),
                                ("priority", .string(priority)), ("customer_id", customer.map { JSON.number(Double($0.id)) }),
                                ("no_billing", noBilling && customer != nil ? .bool(true) : nil))
                let attached = files
                perform($busy) {
                    let sent = await repo.send("POST", "/api/v1/tickets", body: body, title: "Neues Ticket: \(subject)", files: attached)
                    if report(sent, "Ticket angelegt.") {
                        if case .done(let d) = sent, let id = d?.int("id"), id > 0 { nav.replace(.ticket(id)) } else { nav.back() }
                    }
                }
            }
            .disabled(subject.trimmingCharacters(in: .whitespaces).isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .navigationTitle("Neues Ticket")
    }
}
