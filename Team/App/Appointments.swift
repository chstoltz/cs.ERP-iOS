import SwiftUI
import TipKit
import CsKit

/// Termine mit eingerechnetem, noch nicht übertragenem Ein-/Auschecken.
@MainActor func overlaid(_ rows: [JSON]) -> [JSON] { rows.map { Repo.shared.overlay($0) } }

private func dayOf(_ d: Date?) -> Date? { d.map { Time.calendar.startOfDay(for: $0) } }

struct AppointmentStatus: View {
    let a: JSON
    var body: some View {
        if a.running { Badge(text: "Läuft seit " + Fmt.time(a.time("checkin_at")), color: .green) }
        else { Badge(text: Labels.appointment(a.str("status")), color: statusColor(a.str("status"))) }
    }
}

struct AppointmentCard: View {
    let a: JSON
    var actions = false
    var showDay = false
    @Environment(Repo.self) private var repo

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            NavLink(Screen.appointment(a.int("id"))) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        let start = a.time("start")
                        let range = Fmt.range(start, a.time("end"))
                        Text((showDay && start != nil ? Fmt.day(start!) + ", " : "") + (range.isEmpty ? (a.str("wish").isEmpty ? "Ohne Termin" : a.str("wish")) : range))
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
                        Spacer()
                        AppointmentStatus(a: a)
                    }
                    Text(a.str("subject")).font(.headline)
                    Muted(a.str("customer_name"))
                    Muted(a.str("location"))
                    if a.int("assigned_to") != repo.session?.userId {
                        Muted(a.str("assigned_name").isEmpty ? "Noch niemandem zugewiesen" : "Techniker:in: " + a.str("assigned_name"))
                    }
                }
            }
            if actions && !a.departText.isEmpty && a.int("assigned_to") == repo.session?.userId,
               let d = a.time("depart_at"), Time.calendar.isDateInToday(d) {
                Label(a.departText, systemImage: "car.side").font(.footnote).foregroundStyle(Color.accentColor)
            }
            if actions { liveHint; VisitActions(a: a) }
            if actions && repo.session?.vehicle == true && a.str("kind") == "onsite" && !a.str("location").isEmpty && a.str("checkin_at").isEmpty
                && a.int("assigned_to") == repo.session?.userId {
                ChargingStations(a: a)
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(a.running ? Color.green.opacity(0.08) : nil)
    }

    @ViewBuilder private var liveHint: some View {
        if let t = repo.session?.tracking, let live = Geo.tracks([a], beforeMinutes: t.int("minutes_before", 15), ended: { _ in false }).first {
            let now = Date()
            if live.active(now) && !Location.mayWatch {
                Text("Live-Anfahrt: Standortfreigabe fehlt (Einstellungen).").font(.footnote).foregroundStyle(.red)
            } else if live.active(now) {
                Text("Ihre Anfahrt ist auf Kundenseite sichtbar bis zum Einchecken.").font(.footnote).foregroundStyle(.orange)
            } else if now < live.from && Time.calendar.isDate(live.from, inSameDayAs: now) {
                Muted("Ab \(Fmt.time(live.from)) Uhr ist Ihre Anfahrt auf Kundenseite sichtbar.")
            }
        }
    }
}

/// Ein-/Auschecken, Anrufen, Navigation
struct VisitActions: View {
    let a: JSON
    var checkoutOpen = false
    @Environment(Repo.self) private var repo
    @State private var busy = false
    @State private var checkout = false
    @State private var late = false
    @State private var charge: JSON?

    var body: some View {
        let id = a.int("id")
        let write = repo.session?.writes("termine") == true && a.str("status") == "confirmed"
        let phone = a.str("customer_phone")
        let route = !a.str("location").isEmpty && a.str("kind") == "onsite"
        let undo = write && a.running && a.str("checkin_source") == "geofence"
        VStack(spacing: 8) {
            // Hauptaktion über die ganze Breite
            if write && Assignments.canCheckIn(a) {
                BusyButton(title: "Einchecken", icon: "play.fill", busy: busy, wide: true) {
                    let at = Date()
                    perform($busy) {
                        let p = await Location.current()
                        report(await repo.checkIn(id, title: a.title, at: at, lat: p?.coordinate.latitude, lng: p?.coordinate.longitude,
                                                  accuracy: p?.horizontalAccuracy, auto: false), "Eingecheckt um \(Fmt.time(at)).")
                    }
                }
            } else if write && a.running {
                BusyButton(title: "Auschecken", icon: "stop.fill", busy: busy, tint: .green, wide: true) { checkout = true }
            }
            // Weitere Aktionen als gleich breite Kacheln
            if write && a.str("checkin_at").isEmpty, let start = a.time("start"), Time.calendar.isDateInToday(start),
               a.int("assigned_to") == repo.session?.userId {
                ActionTile(title: "Ich verspäte mich", icon: "hourglass", tint: .orange) { late = true }.disabled(busy)
            }
            if undo || !phone.isEmpty || route {
                HStack(spacing: 8) {
                    if undo {
                        ActionTile(title: "Rückgängig", icon: "arrow.uturn.backward", tint: .red) {
                            perform($busy) { report(await repo.undoCheckIn(id), "Einchecken zurückgenommen.") }
                        }.disabled(busy)
                    }
                    if !phone.isEmpty { ActionTile(title: "Anrufen", icon: "phone.fill") { Open.dial(phone) } }
                    if route {
                        ActionTile(title: "Route", icon: "car.fill") {
                            guard a.int("assigned_to") == repo.session?.userId, a.str("checkin_at").isEmpty else { return Open.navigate(a.str("location")) }
                            perform($busy) {
                                // Dienstwagen fast leer? Dann eine freie Ladesäule nahe dem Einsatzort anbieten
                                let hint = try? await withTimeout(6) { try await repo.direct("GET", "/api/v1/termine/\(id)/ladesaeule").obj("data")?.obj("hint") }
                                if let hint = hint ?? nil, hint.bool("sinnvoll"), !hint.list("stationen").isEmpty { charge = hint } else { Open.navigate(a.str("location")) }
                            }
                        }.disabled(busy)
                    }
                }
            }
        }
        .padding(.top, 4)
        .onAppear { if checkoutOpen && a.running { checkout = true } }
        .confirmationDialog("Ich verspäte mich", isPresented: $late, titleVisibility: .visible) {
            ForEach([10, 15, 20, 30, 45, 60, 90, 120], id: \.self) { m in
                Button(Fmt.minutes(m) + (a.time("start").map { " – Ankunft ca. \(Fmt.time($0.addingTimeInterval(Double(m) * 60))) Uhr" } ?? "")) {
                    perform($busy) {
                        let sent = await repo.send("POST", "/api/v1/termine/\(id)/verspaetung", body: json(("minutes", .number(Double(m)))), title: "Verspätung: \(a.title)")
                        var notified = true
                        if case .done(let d) = sent { notified = d?.bool("customer_notified") ?? true }
                        _ = report(sent, notified ? "Kund:in benachrichtigt." : "Gespeichert – auf Kundenseite ist keine App eingerichtet. Bitte anrufen.")
                        if !notified && !phone.isEmpty { Open.dial(phone) }
                    }
                }
            }
        } message: { Text("Die neue Ankunftszeit geht als Push-Nachricht an die Kundenseite.") }
        .confirmationDialog("Freie Ladesäule am Ziel", isPresented: Binding(get: { charge != nil }, set: { if !$0 { charge = nil } }), titleVisibility: .visible, presenting: charge) { h in
            let st = h.list("stationen")[0]
            Button("Zur Ladesäule (\(st.int("entfernung_m")) m)") { Open.navigate(lat: st.dbl("lat") ?? 0, lon: st.dbl("lon") ?? 0, label: "Ladesäule " + st.str("adresse")) }
            Button("Direkt zum Einsatzort") { Open.navigate(a.str("location")) }
            Button("Abbrechen", role: .cancel) {}
        } message: { h in
            let st = h.list("stationen")[0]
            let info = [st.str("betreiber"), st.str("adresse"), st.dbl("max_kw").map { "bis \(Int($0)) kW" } ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
            Text("\(st.int("entfernung_m")) m vom Einsatzort: \(info)." + (h.dbl("soc").map { " Akku \(Int($0)) %." } ?? "") + (h.str("grund").isEmpty ? "" : " " + h.str("grund")))
        }
        .sheet(isPresented: $checkout) {
            CheckoutSheet(a: a, shown: $checkout, busy: $busy).presentationDetents([.large])
        }
    }
}

struct StaffToday: View {
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav
    @State private var r = Remote("/api/v1/einsatz")
    @State private var webLogin = false

    var body: some View {
        let rows = overlaid(r.rows)
        let groups = Assignments.groups(rows)
        Page("Einsatz", [r], content: {
            if repo.session?.geofence != nil && !repo.store.geofence {
                Notice(text: "Automatisch einchecken, sobald Sie am Terminort sind?", icon: "location", action: "Einrichten") { nav.go(.settings) }
            }
            if repo.session?.vehicle == true { VehicleCard() }
            if r.json != nil && rows.isEmpty { Muted("Heute und morgen keine eigenen Termine.") }
            ForEach(groups, id: \.0) { g in
                Section(g.0) {
                    ForEach(g.1, id: \.rowId) { a in AppointmentCard(a: a, actions: a.str("status") == "confirmed").appointmentRow(a) }
                }
            }
        }, actions: {
            Button { webLogin = true } label: { Image(systemName: "qrcode.viewfinder") }
                .accessibilityLabel("Am PC anmelden")
            NavLink(Screen.search, icon: true) { Image(systemName: "magnifyingglass") }.accessibilityLabel("Suchen")
        })
        .sheet(isPresented: $webLogin) { WebLoginSheet() }
        .onChange(of: groups.flatMap(\.1).map(\.rowId), initial: true) { _, ids in nav.visible["einsatz"] = ids.map { .appointment($0) } }
    }
}

struct StaffAppointments: View {
    @Environment(Repo.self) private var repo
    @State private var filter = FocusSettings.appointmentFilter
    @State private var upcoming = Remote(Repo.upcomingPath())
    @State private var requests = Remote("/api/v1/termine?status=requested&limit=200")

    var body: some View {
        let source = filter == "anfragen" ? requests : upcoming
        let today = Time.calendar.startOfDay(for: Date())
        let uid = repo.session?.userId
        let rows = overlaid(source.rows).filter {
            filter == "anfragen" || (["confirmed", "done", "requested"].contains($0.str("status")) && (dayOf($0.time("start")).map { $0 >= today } ?? true)
                && (filter == "alle" || $0.int("assigned_to") == uid))
        }
        let days = Dictionary(grouping: rows) { dayOf($0.time("start")) }
        let keys = days.keys.sorted { ($0 ?? .distantFuture) < ($1 ?? .distantFuture) }
        Page("Termine", [upcoming, requests]) {
            Picker("Filter", selection: $filter) {
                Text("Alle").tag("alle")
                Text("Meine").tag("meine")
                Text(requests.rows.isEmpty ? "Anfragen" : "Anfragen (\(requests.rows.count))").tag("anfragen")
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            TipView(SwipeTip()).listRowBackground(Color.clear)
            if source.json != nil && rows.isEmpty { Muted(filter == "anfragen" ? "Keine offenen Anfragen." : "In den nächsten 14 Tagen keine Termine.") }
            ForEach(keys, id: \.self) { day in
                Section(day.map { Fmt.day($0) } ?? "Ohne Termin") {
                    ForEach(days[day] ?? [], id: \.rowId) { a in AppointmentCard(a: a).appointmentRow(a) }
                }
            }
        } actions: {
            NavLink(Screen.week, icon: true) { Image(systemName: "calendar.day.timeline.left") }.accessibilityLabel("Wochenansicht")
            if repo.session?.writes("termine") == true {
                NavLink(Screen.appointmentEdit(nil), icon: true) { Image(systemName: "calendar.badge.plus") }.accessibilityLabel("Neuer Termin")
                    .keyboardShortcut("n", modifiers: .command)
            }
        }
        .onChange(of: rows.map(\.rowId), initial: true) { _, ids in Nav.shared.visible["termine"] = ids.map { .appointment($0) } }
    }
}

/// Wischen, Kontextmenü mit Vorschau, Ziehen und „In neuem Fenster“ für einen Termin in einer Liste.
struct AppointmentRow: ViewModifier {
    let a: JSON
    @Environment(Repo.self) private var repo
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var windows
    @State private var cancel = false

    func body(content: Content) -> some View {
        let id = a.int("id")
        let open = repo.session?.writes("termine") == true && ["requested", "confirmed"].contains(a.str("status")) && a.str("checkin_at").isEmpty && !a.bool("pending")
        content
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if open {
                    Button { cancel = true } label: { Label(a.str("status") == "requested" ? "Ablehnen" : "Absagen", systemImage: "xmark.circle") }.tint(.red)
                }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if open && a.str("status") == "confirmed" {
                    Button {
                        perform { report(await repo.send("POST", "/api/v1/termine/\(id)/erledigt", body: [:], title: "Termin erledigt: \(a.str("subject"))"), "Als erledigt markiert.") }
                    } label: { Label("Erledigt", systemImage: "checkmark.circle") }.tint(.green)
                }
            }
            .contextMenu {
                if !a.str("customer_phone").isEmpty { Button("Anrufen", systemImage: "phone") { Open.dial(a.str("customer_phone")) } }
                if !a.str("location").isEmpty && a.str("kind") == "onsite" { Button("Route", systemImage: "car") { Open.navigate(a.str("location")) } }
                if a.int("customer_id") > 0 && repo.session?.writes("tickets") == true {
                    Button("Ticket anlegen", systemImage: "ticket") { Nav.shared.go(.ticketNew(Pick(id: a.int("customer_id"), name: a.str("customer_name")))) }
                }
                ShareLink(item: a.shareText) { Label("Teilen", systemImage: "square.and.arrow.up") }
                if windows { Button("In neuem Fenster öffnen", systemImage: "macwindow.badge.plus") { openWindow(value: Screen.appointment(id)) } }
            } preview: {
                AppointmentPreview(a: a)
            }
            .draggable(a.shareText)
            .sheet(isPresented: $cancel) { CancelSheet(a: a, shown: $cancel).presentationDetents([.medium]) }
    }
}

extension View {
    func appointmentRow(_ a: JSON) -> some View { modifier(AppointmentRow(a: a)) }
}

/// Vorschau im Kontextmenü
struct AppointmentPreview: View {
    let a: JSON
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let s = a.time("start") { Text(Fmt.day(s) + ", " + Fmt.range(s, a.time("end"))).font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor) }
            Text(a.str("subject")).font(.headline)
            Muted(a.str("customer_name"))
            Muted(a.str("location"))
            if !a.str("message").isEmpty { Text(a.str("message")).font(.footnote).lineLimit(6) }
            if !a.departText.isEmpty { Label(a.departText, systemImage: "car.side").font(.footnote) }
        }
        .padding()
        .frame(width: 320, alignment: .leading)
    }
}

/// Absagen bzw. Ablehnen mit Grund und Benachrichtigung.
struct CancelSheet: View {
    let a: JSON
    @Binding var shown: Bool
    @Environment(Repo.self) private var repo
    @State private var reason = ""
    @State private var notify = "none"

    var body: some View {
        let id = a.int("id")
        NavigationStack {
            Form {
                Section(a.title) {
                    TextField("Grund (optional)", text: $reason, axis: .vertical).lineLimit(2...5)
                    Select("Kund:innen benachrichtigen", notifyOptions, $notify)
                }
            }
            .navigationTitle(a.str("status") == "requested" ? "Anfrage ablehnen" : "Termin absagen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { shown = false } }
                ToolbarItem(placement: .destructiveAction) {
                    Button(a.str("status") == "requested" ? "Ablehnen" : "Absagen", role: .destructive) {
                        shown = false
                        let subject = a.str("subject")
                        let body = json(("reason", .string(reason)), ("notify", .string(notify)))
                        perform { report(await repo.send("POST", "/api/v1/termine/\(id)/absagen", body: body, title: "Termin absagen: \(subject)"), "Termin abgesagt.") }
                    }
                }
            }
        }
    }
}

/// Einzelner Termin; offline auch aus den Listen, falls er selbst noch nie geöffnet war.
struct AppointmentScreen: View {
    let id: Int
    let checkout: Bool
    @Environment(Repo.self) private var repo
    @State private var r: Remote
    @State private var today = Remote("/api/v1/einsatz")
    @State private var upcoming = Remote(Repo.upcomingPath())
    @State private var busy = false
    @State private var cancel = false
    @State private var calendar = false
    @Environment(Nav.self) private var nav

    init(id: Int, checkout: Bool) {
        self.id = id
        self.checkout = checkout
        _r = State(initialValue: Remote("/api/v1/termine/\(id)"))
    }

    var body: some View {
        let base = r.data ?? (today.rows + upcoming.rows).first { $0.int("id") == id }
        let a = base.map { repo.overlay($0) }
        let write = repo.session?.writes("termine") == true
        Page(a?.str("subject") ?? "Termin", [r]) {
            if let a {
                Section {
                    let start = a.time("start")
                    HStack {
                        VStack(alignment: .leading) {
                            if let start { Text(Fmt.day(start)).font(.title3.weight(.semibold)) }
                            let range = Fmt.range(start, a.time("end"))
                            Text(range.isEmpty ? a.str("wish") : range).foregroundStyle(Color.accentColor)
                        }
                        Spacer()
                        AppointmentStatus(a: a)
                    }
                    if a.bool("pending") { Muted("Wird übertragen, sobald wieder Verbindung besteht.") }
                    if repo.session?.reads("kunden") == true && a.int("customer_id") > 0 {
                        NavLink(Screen.customer(a.int("customer_id"))) { Value("Kund:in", a.str("customer_name")) }
                    } else {
                        Value("Kund:in", a.str("customer_name"))
                    }
                    Value("Ort", a.str("location"))
                    Value("Techniker:in", a.str("assigned_name"))
                    if let eta = a.time("delay_eta"), a.str("checkin_at").isEmpty { Value("Verspätung", "Neue Ankunft ca. \(Fmt.time(eta)) Uhr") }
                    Value("Nachricht", a.str("message"))
                    if !a.departText.isEmpty { Value("Losfahren", a.departText.replacingOccurrences(of: "Losfahren um ", with: "")) }
                    if a.str("checkout_at").isEmpty && a["signature"] != .null {
                        Value("Unterschrift", a.bool("signature", true) ? "beim Auschecken einholen" : "nicht nötig")
                    }
                    Value("Eingecheckt", Fmt.stamp(a.time("checkin_at")) + (a.str("checkin_source") == "geofence" ? " (automatisch)" : ""))
                    Value("Ausgecheckt", Fmt.stamp(a.time("checkout_at")))
                    Value("Erledigt", a.str("work_notes"))
                    if !a.str("signed_by").isEmpty { Value("Unterschrieben", "\(a.str("signed_by")), \(Fmt.stamp(a.time("signed_at")))") }
                    Value("Grund", a.str("decline_reason"))
                }
                Section { VisitActions(a: a, checkoutOpen: checkout) }
                if repo.session?.vehicle == true && a.str("kind") == "onsite" && a.str("checkin_at").isEmpty && a.str("status") == "confirmed"
                    && a.int("assigned_to") == repo.session?.userId {
                    Section { ChargingStations(a: a) }
                }
                if !a.str("checkin_at").isEmpty && a.int("customer_id") > 0 && !a.bool("pending") { VisitFiles(a: a) }
                if a.int("customer_id") > 0 && !a.bool("pending") && (a.bool("items_editable") || a.int("items_count") > 0) { VisitItems(a: a) }
                if write && a.str("status") == "requested" {
                    BusyButton(title: "Bestätigen oder verschieben", icon: "checkmark") { nav.go(.appointmentEdit(id)) }
                }
                if write && ["requested", "confirmed"].contains(a.str("status")) && a.str("checkin_at").isEmpty {
                    Section {
                        // gleich breite Kacheln wie bei den Einsatz-Aktionen
                        HStack(spacing: 8) {
                            if a.str("status") == "confirmed" {
                                ActionTile(title: "Erledigt", icon: "checkmark.circle.fill", tint: .green, busy: busy) {
                                    perform($busy) { report(await repo.send("POST", "/api/v1/termine/\(id)/erledigt", body: [:], title: "Termin erledigt: \(a.str("subject"))"), "Als erledigt markiert.") }
                                }.disabled(busy)
                            }
                            ActionTile(title: a.str("status") == "requested" ? "Ablehnen" : "Absagen", icon: "xmark.circle.fill", tint: .red) { cancel = true }.disabled(busy)
                        }
                    }
                }
            }
        }
        .toolbar {
            if let a {
                ShareLink(item: a.shareText) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Teilen")
                if a.time("start") != nil {
                    Button { calendar = true } label: { Image(systemName: "calendar.badge.plus") }.accessibilityLabel("In Kalender eintragen")
                }
            }
            if write, let a, ["requested", "confirmed"].contains(a.str("status")), a.str("checkin_at").isEmpty {
                NavLink(Screen.appointmentEdit(id), icon: true) { Image(systemName: "pencil") }.accessibilityLabel("Termin bearbeiten")
            }
        }
        .sheet(isPresented: $cancel) { if let a { CancelSheet(a: a, shown: $cancel).presentationDetents([.medium]) } }
        .sheet(isPresented: $calendar) { if let a { CalendarSheet(a: a, shown: $calendar).ignoresSafeArea() } }
        .userActivity(AppIds.bundle + ".termin") { act in
            act.title = a?.title ?? "Termin"
            act.userInfo = ["url": "/termine/\(id)"]
            act.targetContentIdentifier = "/termine/\(id)"
        }
    }
}

let notifyOptions = [JsonOption("off", "Nicht benachrichtigen"), JsonOption("none", "Nur Push in der App"), JsonOption("email", "E-Mail"), JsonOption("sms", "SMS"), JsonOption("both", "E-Mail und SMS")]

struct CustomerAppointmentsScreen: View {
    let customer: Pick
    @Environment(Repo.self) private var repo
    @State private var r: Remote

    init(customer: Pick) {
        self.customer = customer
        _r = State(initialValue: Remote("/api/v1/termine?customer_id=\(customer.id)&limit=200"))
    }

    var body: some View {
        Page("Termine: \(customer.name)", [r]) {
            if r.json != nil && r.rows.isEmpty { Muted("Keine Termine.") }
            ForEach(r.rows.reversed(), id: \.rowId) { AppointmentCard(a: $0, showDay: true) }
        } actions: {
            if repo.session?.writes("termine") == true {
                NavLink(Screen.appointmentEdit(nil, customer: customer), icon: true) { Image(systemName: "calendar.badge.plus") }.accessibilityLabel("Neuer Termin")
            }
        }
    }
}

/// Termin anlegen, bestätigen oder verschieben.
struct AppointmentForm: View {
    let id: Int?
    let preset: Pick?
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav
    @State private var r: Remote
    @State private var staff = Remote("/api/v1/mitarbeiter")
    @State private var address = Remote(nil)
    @State private var loaded: Bool
    @State private var customer: Pick?
    @State private var subject = ""
    @State private var start: Date
    @State private var dated: Bool
    @State private var minutes = "60"
    @State private var location = ""
    @State private var assigned = ""
    @State private var notify = "none"
    @State private var noBilling = false
    @State private var signature = Repo.shared.session?.boot.bool("signature_default", true) ?? true
    @State private var busy = false

    init(id: Int?, preset: Pick?) {
        self.id = id
        self.preset = preset
        _r = State(initialValue: Remote(id.map { "/api/v1/termine/\($0)" }))
        _loaded = State(initialValue: id == nil)
        _customer = State(initialValue: preset)
        _dated = State(initialValue: id == nil)
        // Vorschlag: nächste volle Stunde
        let c = Time.calendar
        let next = c.date(byAdding: .hour, value: 1, to: Date()) ?? Date()
        _start = State(initialValue: c.date(bySetting: .minute, value: 0, of: next) ?? next)
    }

    private static let local: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f
    }()

    private var durations: [JsonOption] {
        var list: [Int] = [30, 60, 90, 120, 180, 240, 480]
        if let m = Int(minutes), !list.contains(m) { list.append(m) }
        return list.sorted().map { m in JsonOption(String(m), m % 60 == 0 ? "\(m / 60) Std." : "\(m) Min.") }
    }

    private var ready: Bool {
        (customer?.id ?? 0) > 0 && !subject.trimmingCharacters(in: .whitespaces).isEmpty && dated
    }

    private func save() {
        let end = start.addingTimeInterval(Double(Int(minutes) ?? 60) * 60)
        let tech: JSON? = Int(assigned).map { JSON.number(Double($0)) }
        var body: JSON = [:]
        body["subject"] = .string(subject.trimmingCharacters(in: .whitespaces))
        body["start"] = .string(Self.local.string(from: start))
        body["end"] = .string(Self.local.string(from: end))
        body["location"] = .string(location.trimmingCharacters(in: .whitespaces))
        body["assigned_to"] = tech ?? .null
        body["notify"] = .string(notify)
        if id == nil && noBilling { body["no_billing"] = .bool(true) }
        body["signature"] = .bool(signature)
        let title = subject
        let id = self.id
        let customerId = customer?.id ?? 0
        perform($busy) {
            let sent: Sent
            if let id {
                sent = await repo.send("PATCH", "/api/v1/termine/\(id)", body: body, title: "Termin: \(title)")
            } else {
                body["customer_id"] = .number(Double(customerId))
                sent = await repo.send("POST", "/api/v1/termine", body: body, title: "Neuer Termin: \(title)")
            }
            guard report(sent, id == nil ? "Termin angelegt." : "Termin gespeichert.") else { return }
            if id == nil, case .done(let d) = sent, let n = d?.int("id"), n > 0 { nav.replace(.appointment(n)) } else { nav.back() }
        }
    }

    /// Gespeicherten Termin einmal in das Formular übernehmen.
    private func fill(_ a: JSON) {
        guard !loaded else { return }
        loaded = true
        customer = Pick(id: a.int("customer_id"), name: a.str("customer_name"))
        subject = a.str("subject")
        location = a.str("location")
        signature = a.bool("signature", true)
        assigned = a["assigned_to"].isNull ? "\(repo.session?.userId ?? 0)" : a.str("assigned_to")
        guard let s = a.time("start") else { return }
        start = s
        dated = true
        if let e = a.time("end") { minutes = "\(Int(e.timeIntervalSince(s) / 60))" }
    }

    private var addressPath: String? {
        guard id == nil, let c = customer, c.id > 0, repo.session?.reads("kunden") == true else { return nil }
        return "/api/v1/kunden/\(c.id)"
    }

    private var startBinding: Binding<Date> { Binding(get: { start }, set: { start = $0; dated = true }) }

    var body: some View {
        Form {
            if id == nil { CustomerPicker(pick: $customer) } else { Muted(customer?.name ?? "") }
            Section {
                TextField("Betreff", text: $subject)
                DatePicker("Beginn", selection: startBinding).environment(\.locale, Locale(identifier: "de_DE"))
                Select("Dauer", durations, $minutes)
                TextField("Ort", text: $location)
                Select("Techniker:in", staff.rows.map { JsonOption($0.str("id"), $0.str("name")) }, $assigned)
                Select("Kund:innen benachrichtigen", notifyOptions, $notify)
                Toggle(isOn: $signature) { VStack(alignment: .leading) { Text("Unterschrift einholen"); Muted("Beim Auschecken danach fragen (überspringen geht immer)") } }
                if id == nil {
                    Toggle(isOn: $noBilling) { VStack(alignment: .leading) { Text("Nicht berechnen"); Muted("Kostenlos, erscheint nicht in der Abrechnung") } }
                }
            }
            BusyButton(title: id == nil ? "Termin anlegen" : "Speichern und bestätigen", icon: "checkmark", busy: busy) { save() }
                .disabled(!ready)
        }
        .navigationTitle(id == nil ? "Neuer Termin" : "Termin bearbeiten")
        .task { await r.load(); await staff.load() }
        .onAppear { if assigned.isEmpty && id == nil { assigned = "\(repo.session?.userId ?? 0)" } }
        .onChange(of: r.data) { _, a in if let a { fill(a) } }
        .follow(address, addressPath)
        .onChange(of: customer) { _, _ in if id == nil { location = "" } }
        .onChange(of: address.data) { _, c in if let c, location.isEmpty { location = customerAddress(c) } }
    }
}

