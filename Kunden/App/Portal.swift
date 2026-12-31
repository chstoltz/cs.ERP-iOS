import SwiftUI
import CsKit

/* Ansichten für Kunden */

extension JSON {
    /// Ab wann sich die Anfahrt verfolgen lässt (aus der Terminliste); nil = bei diesem Termin nie.
    var liveFrom: Date? { obj("tracking").flatMap { $0.time("from") } }
    var liveUntil: Date? { obj("tracking").flatMap { $0.time("until") } }
}

struct CustomerHome: View {
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav
    @State private var r = Remote("/api/v1/portal")
    @State private var appointments = Remote("/api/v1/portal/termine")
    @State private var tickets = Remote("/api/v1/portal/tickets")

    var body: some View {
        let s = repo.session
        let write = s?.writes("portal") == true
        let now = Date()
        let next = appointments.rows.filter { $0.str("status") == "confirmed" && (($0.time("end") ?? $0.time("start")).map { $0 > now } ?? false) }
            .min { ($0.time("start") ?? .distantFuture) < ($1.time("start") ?? .distantFuture) }
        let company = s?.company.str("name") ?? ""
        Page(company.isEmpty ? "Übersicht" : company, [r, appointments, tickets]) {
            Text("Guten Tag, \(s?.name ?? "")").font(.title2.weight(.semibold)).listRowBackground(Color.clear)
            if let d = r.data {
                let tech = d.obj("technician")
                let vacation = tech?.obj("vacation")
                if d.bool("absent") {
                    let back = vacation?.str("first_workday") ?? ""
                    Notice(text: (tech?.str("name") ?? "Ihr:e Techniker:in") + " ist zurzeit im Urlaub" + (back.isEmpty ? "" : " und ab \(Fmt.isoDate(back)) wieder da")
                           + ". Bitte stellen Sie eine Anfrage, wir kümmern uns darum.", icon: "beach.umbrella", color: .orange)
                } else if let vacation, let tech {
                    Notice(text: "\(tech.str("name")) ist vom \(Fmt.isoDate(vacation.str("start"))) bis \(Fmt.isoDate(vacation.str("end"))) im Urlaub.", icon: "beach.umbrella")
                }
                Section {
                    // Bei Abwesenheit liefert der Server keine Nummer: dann gibt es nur Anfragen
                    if let contact = d.obj("contact") {
                        BusyButton(title: "\(contact.str("name")) anrufen", icon: "phone") { Open.dial(contact.str("number")) }
                    }
                    if write { BusyButton(title: "Neue Anfrage", icon: "ticket", prominent: false) { nav.go(.portalTicketNew) } }
                    if write && d.bool("can_request_appointment") {
                        BusyButton(title: "Termin anfragen", icon: "calendar.badge.plus", prominent: false) { nav.go(.portalRequest) }
                    }
                }
            }
            if let next {
                Section("Nächster Termin") { PortalAppointment(a: next) }
            }
            let open = tickets.rows.filter { $0.str("status") != "closed" }
            if !open.isEmpty {
                Section("Offene Anfragen") {
                    ForEach(Array(open.prefix(5)), id: \.rowId) { t in
                        NavLink(Screen.portalTicket(t.rowId)) { TicketCard(t: t, customer: true) }
                    }
                }
            }
        }
    }
}

struct PortalAppointment: View {
    let a: JSON
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav
    @State private var busy = false
    @State private var ask = false
    @State private var reason = ""

    var body: some View {
        let start = a.time("start")
        let now = Date()
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(start.map { Fmt.day($0) + ", " + Fmt.range($0, a.time("end")) } ?? "Termin offen").font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
                Spacer()
                Badge(text: Labels.appointment(a.str("status")), color: statusColor(a.str("status")))
            }
            Text(a.str("subject")).font(.headline)
            Muted(a.str("location"))
            // Live-Anfahrt: ab der Freigabe bis zum Einchecken des Technikers
            if a.str("status") == "confirmed" && !a.bool("checked_in"), let from = a.liveFrom, let until = a.liveUntil, until > now {
                if now >= from {
                    BusyButton(title: "Anfahrt live verfolgen", icon: "car") { nav.go(.portalLive(a.rowId)) }
                } else if Time.calendar.isDate(from, inSameDayAs: now) {
                    Muted("Ab \(Fmt.time(from)) Uhr können Sie die Anfahrt live verfolgen.")
                }
            }
            if let fb = a.obj("feedback") {
                Text(String(repeating: "★", count: fb.int("rating")) + String(repeating: "☆", count: 5 - fb.int("rating"))).foregroundStyle(.orange).font(.title3)
                    .accessibilityLabel("Ihre Bewertung: \(fb.int("rating")) von 5 Sternen")
            } else if a.bool("feedback_open") && repo.session?.writes("portal") == true {
                FeedbackForm(id: a.rowId, subject: a.str("subject"))
            }
            if repo.session?.writes("portal") == true && ["requested", "confirmed"].contains(a.str("status")) && (start.map { $0 > now } ?? true) {
                BusyButton(title: a.str("status") == "requested" ? "Zurückziehen" : "Absagen", icon: "xmark", busy: busy, prominent: false, role: .destructive) { ask = true }
            }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
        .alert("Termin absagen?", isPresented: $ask) {
            TextField("Grund (optional)", text: $reason)
            Button("Abbrechen", role: .cancel) {}
            Button("Absagen", role: .destructive) {
                let body = json(("reason", .string(reason.trimmingCharacters(in: .whitespacesAndNewlines))))
                perform($busy) { report(await repo.send("POST", "/api/v1/portal/termine/\(a.rowId)/absagen", body: body, title: "Termin absagen: \(a.str("subject"))"), "Termin abgesagt.") }
            }
        } message: { Text(a.str("subject")) }
    }
}

struct PortalAppointments: View {
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav
    @State private var r = Remote("/api/v1/portal/termine")
    @State private var info = Remote("/api/v1/portal")

    var body: some View {
        let now = Date()
        let upcoming = r.rows.filter { ["requested", "confirmed"].contains($0.str("status")) && !((($0.time("end") ?? $0.time("start")).map { $0 < now }) ?? false) }
        let ids = Set(upcoming.map(\.rowId))
        let past = r.rows.filter { !ids.contains($0.rowId) }
        Page("Termine", [r, info]) {
            if repo.session?.writes("portal") == true && info.data?.bool("can_request_appointment") == true {
                BusyButton(title: "Termin anfragen", icon: "calendar.badge.plus") { nav.go(.portalRequest) }
            }
            if r.json != nil && r.rows.isEmpty { Muted("Noch keine Termine.") }
            ForEach(upcoming.sorted { ($0.time("start") ?? .distantFuture) < ($1.time("start") ?? .distantFuture) }, id: \.rowId) { PortalAppointment(a: $0) }
            if !past.isEmpty {
                Section("Frühere Termine") { ForEach(past, id: \.rowId) { PortalAppointment(a: $0) } }
            }
        }
    }
}

struct PortalRequestForm: View {
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav
    @State private var r = Remote("/api/v1/portal/terminanfrage")
    @State private var info = Remote("/api/v1/portal")
    @State private var topic = ""
    @State private var subject = ""
    @State private var day = ""
    @State private var time = ""
    @State private var message = ""
    @State private var busy = false

    var body: some View {
        Page("Termin anfragen", [r, info]) {
            if info.data?.bool("can_request_appointment") == false {
                Notice(text: "Terminanfragen sind zurzeit nicht möglich. Bitte stellen Sie stattdessen eine Anfrage.", icon: "beach.umbrella", color: .orange, action: "Anfrage") { nav.replace(.portalTicketNew) }
            } else if let d = r.data {
                let topics = d.options("topics")
                let free = topics.isEmpty || topic == "other"
                Section {
                    if !topics.isEmpty {
                        Picker("Thema", selection: $topic) {
                            Text("Bitte wählen").tag("")
                            ForEach(topics, id: \.value) { Text($0.label).tag($0.value) }
                            if !topics.contains(where: { $0.value == "other" }) { Text("Anderes Thema").tag("other") }
                        }
                    }
                    if free { TextField("Worum geht es?", text: $subject) }
                    Picker("Wunschtag", selection: $day) {
                        Text("Bitte wählen").tag("")
                        ForEach(d.options("days"), id: \.value) { Text($0.label).tag($0.value) }
                    }
                    Picker("Uhrzeit", selection: $time) {
                        Text("Bitte wählen").tag("")
                        ForEach(d["times"].strings, id: \.self) { Text("\($0) Uhr").tag($0) }
                    }
                    TextField("Nachricht (optional)", text: $message, axis: .vertical).lineLimit(3...8)
                }
                BusyButton(title: "Termin anfragen", icon: "paperplane", busy: busy) {
                    let body = json(("topic", .string(topic.isEmpty ? "other" : topic)), ("subject", .string(subject.trimmingCharacters(in: .whitespaces))),
                                    ("day", .string(day)), ("time", .string(time)), ("message", .string(message.trimmingCharacters(in: .whitespacesAndNewlines))))
                    perform($busy) {
                        if report(await repo.send("POST", "/api/v1/portal/termine", body: body, title: "Terminanfrage \(day) \(time)"),
                                  "Anfrage gesendet. Wir melden uns mit einer Bestätigung.") { nav.back() }
                    }
                }
                .disabled(day.isEmpty || time.isEmpty || (free ? subject.trimmingCharacters(in: .whitespaces).isEmpty : topic.isEmpty))
            }
        }
    }
}

struct PortalIt: View {
    @State private var r = Remote("/api/v1/portal/it")

    var body: some View {
        Page("Meine IT", [r]) {
            if let areas = r.data?.list("areas") {
                if areas.isEmpty { Muted("Noch nichts hinterlegt.") }
                ForEach(areas, id: \.self) { area in
                    Section(area.str("label")) {
                        ForEach(area.list("items"), id: \.rowId) { ItItem(item: $0) }
                    }
                }
            }
        }
    }
}

private struct ItItem: View {
    let item: JSON
    @State private var open = false
    var body: some View {
        let fields = item.list("fields")
        DisclosureGroup(isExpanded: $open) {
            ForEach(Array(fields.enumerated()), id: \.offset) { Value($0.element.str("label"), $0.element.str("value")) }
        } label: {
            VStack(alignment: .leading) {
                Text(item.str("title")).font(.headline)
                Muted(item.str("subtitle"))
            }
        }
        .disabled(fields.isEmpty)
    }
}

struct PortalDocumentsScreen: View {
    @State private var r = Remote("/api/v1/portal/belege")

    var body: some View {
        Page("Belege", [r]) {
            if r.json != nil && r.rows.isEmpty { Muted("Noch keine Belege.") }
            ForEach(r.rows, id: \.rowId) { d in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Muted([Labels.document(d.str("type")), d.str("number"), Fmt.isoDate(d.str("date"))].filter { !$0.isEmpty }.joined(separator: " · "))
                        Spacer()
                        Badge(text: Labels.documentStatus(d.str("status")), color: statusColor(d.str("status")))
                    }
                    Text(d.str("subject")).font(.headline)
                    Text(Fmt.money(d.int("gross_cents")))
                    if !d.str("due_date").isEmpty && ["open", "partial"].contains(d.str("status")) { Muted("Fällig am \(Fmt.isoDate(d.str("due_date")))") }
                    FileButton(title: "PDF öffnen", path: d.str("pdf"), name: d.str("number") + ".pdf")
                    if !d.str("girocode").isEmpty {
                        DisclosureGroup { GiroCodeView(path: d.str("girocode"), amount: d.int("gross_cents") - d.int("paid_cents")) } label: {
                            Label("Bezahlen per GiroCode", systemImage: "qrcode")
                        }
                    }
                }
                .buttonStyle(.borderless)
            }
        }
    }
}


/// Kurzes Feedback nach dem Einsatz: Sterne antippen, optional ein Satz.
struct FeedbackForm: View {
    let id: Int
    let subject: String
    @Environment(Repo.self) private var repo
    @State private var rating = 0
    @State private var comment = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Wie war der Einsatz?").font(.subheadline.weight(.semibold))
            HStack(spacing: 6) {
                ForEach(1...5, id: \.self) { n in
                    Button { rating = n } label: {
                        Image(systemName: n <= rating ? "star.fill" : "star").font(.title2).foregroundStyle(n <= rating ? Color.orange : Color.secondary)
                    }
                    .accessibilityLabel("\(n) von 5 Sternen")
                }
            }
            if rating > 0 {
                TextField("Möchten Sie uns noch etwas sagen? (optional)", text: $comment, axis: .vertical).lineLimit(2...4).textFieldStyle(.roundedBorder)
                BusyButton(title: "Absenden", icon: "paperplane", busy: busy) {
                    let body = json(("rating", .number(Double(rating))), ("comment", .string(comment.trimmingCharacters(in: .whitespacesAndNewlines))))
                    perform($busy) { report(await repo.send("POST", "/api/v1/portal/termine/\(id)/bewertung", body: body, title: "Bewertung: \(subject)"), "Danke für Ihre Rückmeldung!") }
                }
            }
        }
    }
}

/// GiroCode (EPC-QR) einer offenen Rechnung: Bild vom Server, die IBAN kommt nicht als Text in die App.
struct GiroCodeView: View {
    let path: String
    let amount: Int
    @Environment(Repo.self) private var repo
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        VStack(spacing: 6) {
            if let image {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFit().frame(width: 220, height: 220).background(Color.white)
                    .accessibilityLabel("GiroCode")
            } else {
                Muted(failed ? "Der GiroCode lässt sich gerade nicht laden." : "GiroCode wird geladen …")
            }
            Muted("Mit der Banking-App scannen (Scan2Bank / Fotoüberweisung): Empfängerkonto, Betrag \(Fmt.money(amount)) und Verwendungszweck sind ausgefüllt.")
        }
        .frame(maxWidth: .infinity)
        .task(id: path) {
            image = (try? await repo.bytes(path)).flatMap(UIImage.init(data:))
            failed = image == nil
        }
    }
}
