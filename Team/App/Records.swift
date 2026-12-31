import SwiftUI
import CsKit

func customerAddress(_ c: JSON) -> String {
    let street = [c.str("street"), c.str("house_number")].filter { !$0.isEmpty }.joined(separator: " ")
    let city = [c.str("zip"), c.str("city")].filter { !$0.isEmpty }.joined(separator: " ")
    return [street, city].filter { !$0.isEmpty }.joined(separator: ", ")
}

func areaIcon(_ key: String) -> String {
    switch key {
    case "assets": return "desktopcomputer"
    case "netzwerke": return "network"
    case "standorte": return "mappin.and.ellipse"
    case "lieferanten": return "truck.box"
    case "zugangsdaten": return "key"
    case "lizenzen": return "signature"
    case "domains": return "globe"
    case "dienste": return "square.stack.3d.up"
    case "vertraege": return "doc.text"
    default: return "folder"
    }
}

/// Kundenliste; ohne Netz wird im Zwischenspeicher gesucht.
@MainActor @Observable
final class CustomerSearch {
    let all = Remote("/api/v1/kunden?limit=200")
    let found = Remote(nil)
    var search = ""

    var foundPath: String? { search.count >= 2 ? "/api/v1/kunden?limit=50&q=\(Url.enc(search))" : nil }
    var source: Remote { search.count >= 2 ? found : all }

    var rows: [JSON] {
        if search.count < 2 { return all.rows }
        if found.json == nil && !found.loading {
            return all.rows.filter { c in ["name", "number", "city", "phone", "mobile", "last_name"].contains { c.str($0).localizedCaseInsensitiveContains(search) } }
        }
        return found.rows
    }
}

/// Auswahl eines Kunden in Formularen.
struct CustomerPicker: View {
    @Binding var pick: Pick?
    @State private var open = false

    var body: some View {
        Section("Kund:in") {
            Button { open = true } label: {
                HStack { Label(pick?.name ?? "Kund:in wählen", systemImage: "person"); Spacer(); Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
            }
        }
        .sheet(isPresented: $open) {
            NavigationStack { CustomerChooser { pick = $0; open = false } }
        }
    }
}

private struct CustomerChooser: View {
    let chosen: (Pick) -> Void
    @State private var s = CustomerSearch()
    @State private var q = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if s.rows.isEmpty { Muted(s.source.loading ? "Suche …" : "Nichts gefunden.") }
            ForEach(s.rows, id: \.rowId) { c in
                Button { chosen(Pick(id: c.rowId, name: c.str("name"))) } label: {
                    VStack(alignment: .leading) {
                        Text(c.str("name")).foregroundStyle(.primary)
                        Muted([c.str("number"), c.str("city")].filter { !$0.isEmpty }.joined(separator: " · "))
                    }
                }
            }
        }
        .navigationTitle("Kund:in wählen")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } } }
        .searchable(text: $q, placement: .navigationBarDrawer(displayMode: .always), prompt: "Kund:in suchen")
        .settle(q, into: $s.search)
        .task { await s.all.load() }
        .follow(s.found, s.foundPath)
    }
}

/* ---------- Kunden ---------- */

struct StaffCustomers: View {
    @Environment(Repo.self) private var repo
    @State private var s = CustomerSearch()
    @State private var q = ""

    var body: some View {
        Page("Kund:innen", [s.all]) {
            if s.rows.isEmpty && !s.source.loading { Muted("Keine Kund:innen gefunden.") }
            ForEach(s.rows, id: \.rowId) { c in
                NavLink(Screen.customer(c.rowId)) {
                    Label {
                        VStack(alignment: .leading) {
                            Text(c.str("name"))
                            Muted([c.str("number"), customerAddress(c)].filter { !$0.isEmpty }.joined(separator: " · "))
                        }
                    } icon: { Image(systemName: c.str("type") == "private" ? "person" : "building.2") }
                }
            }
            if s.source.more { Muted("Es gibt weitere Kund:innen – bitte suchen.") }
        } actions: {
            if repo.session?.writes("kunden") == true {
                NavLink(Screen.sheetNew("kunden", label: "Neue:r Kund:in"), icon: true) { Image(systemName: "plus") }.accessibilityLabel("Neue:r Kund:in")
            }
        }
        .searchable(text: $q, prompt: "Name, Nummer oder Ort")
        .settle(q, into: $s.search)
        .follow(s.found, s.foundPath)
    }
}

struct CustomerScreen: View {
    let id: Int
    @Environment(Repo.self) private var repo
    @State private var r: Remote
    @State private var contacts: Remote

    init(id: Int) {
        self.id = id
        _r = State(initialValue: Remote("/api/v1/kunden/\(id)"))
        _contacts = State(initialValue: Remote("/api/v1/kunden/\(id)/ansprechpartner"))
    }

    var body: some View {
        let s = repo.session
        let c = r.data
        let pick = Pick(id: id, name: c?.str("name") ?? "")
        Page(c?.str("name") ?? "Kund:in", [r, contacts]) {
            if let c {
                Section {
                    Muted(c.str("number"))
                    let address = customerAddress(c)
                    if !address.isEmpty { Text(address) }
                    Value("Telefon", c.str("phone")) { Open.dial(c.str("phone")) }
                    Value("Mobil", c.str("mobile")) { Open.dial(c.str("mobile")) }
                    Value("E-Mail", c.str("email")) { Open.mail(c.str("email")) }
                    HStack {
                        let phone = c.str("mobile").isEmpty ? c.str("phone") : c.str("mobile")
                        if !phone.isEmpty { BusyButton(title: "Anrufen", icon: "phone", prominent: false) { Open.dial(phone) } }
                        if !address.isEmpty { BusyButton(title: "Route", icon: "location.north.line", prominent: false) { Open.navigate(address) } }
                    }
                    .buttonStyle(.borderless)
                }
                Section {
                    NavLink(Screen.sheet("kunden", id)) { Label("Kundendaten", systemImage: "person.text.rectangle") }
                    if s?.reads("termine") == true { NavLink(Screen.customerAppointments(pick)) { Label("Termine", systemImage: "calendar") } }
                    if s?.reads("tickets") == true { NavLink(Screen.customerTickets(pick)) { Label("Tickets", systemImage: "ticket") } }
                    if s?.reads("belege") == true { NavLink(Screen.documents(pick)) { Label("Belege", systemImage: "doc.text") } }
                }
                Section {
                    if contacts.json != nil && contacts.rows.isEmpty { Muted("Keine Ansprechpersonen.") }
                    ForEach(contacts.rows, id: \.rowId) { p in
                        let phone = p.str("mobile").isEmpty ? p.str("phone") : p.str("mobile")
                        HStack {
                            NavLink(Screen.sheet("ansprechpartner", p.rowId)) {
                                VStack(alignment: .leading) {
                                    Text(p.str("name"))
                                    Muted([p.str("title"), phone].filter { !$0.isEmpty }.joined(separator: " · "))
                                }
                            }
                            if !phone.isEmpty {
                                Button { Open.dial(phone) } label: { Image(systemName: "phone") }.buttonStyle(.borderless).accessibilityLabel("\(p.str("name")) anrufen")
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Ansprechpersonen")
                        Spacer()
                        if s?.writes("kunden") == true {
                            NavLink(Screen.sheetNew("ansprechpartner", label: "Neue Ansprechperson", customer: pick), icon: true) { Image(systemName: "plus") }
                                .accessibilityLabel("Neue Ansprechperson")
                        }
                    }
                }
                if s?.reads("it") == true {
                    Section("IT") {
                        ForEach(s?.boot.list("it_areas") ?? [], id: \.self) { a in
                            NavLink(Screen.itArea(a.str("key"), label: a.str("label"), customer: pick)) { Label(a.str("label"), systemImage: areaIcon(a.str("key"))) }
                        }
                    }
                }
            }
        }
    }
}

/* ---------- IT und Artikel ---------- */

struct ItAreaScreen: View {
    let key: String
    let label: String
    let customer: Pick?
    @Environment(Repo.self) private var repo
    @State private var r = Remote(nil)
    @State private var q = ""
    @State private var search = ""

    private var path: String {
        let base = "/api/v1/it/\(key)?limit=200" + (customer.map { "&customer_id=\($0.id)" } ?? "")
        // Pfad wie beim Vorausladen, damit er offline gefunden wird
        if !search.isEmpty { return base + "&q=\(Url.enc(search))" }
        if let customer { return "/api/v1/it/\(key)?customer_id=\(customer.id)&limit=200" }
        return base
    }

    var body: some View {
        Page(label, [r]) {
            if let customer { Muted(customer.name) }
            if r.json != nil && r.rows.isEmpty { Muted("Keine Einträge.") }
            ForEach(r.rows, id: \.rowId) { e in
                let owner = e.str("company").isEmpty ? [e.str("first_name"), e.str("last_name")].filter { !$0.isEmpty }.joined(separator: " ") : e.str("company")
                let kind = e.str("category_name").isEmpty ? e.str("type_name") : e.str("category_name")
                let model = [e.str("manufacturer"), e.str("model")].filter { !$0.isEmpty }.joined(separator: " ")
                NavLink(Screen.sheet(key, e.rowId)) {
                    Label {
                        VStack(alignment: .leading) {
                            Text(e.str("label"))
                            Muted([kind, model, customer == nil ? owner : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                        }
                    } icon: { Image(systemName: areaIcon(key)) }
                }
            }
            if r.more { Muted("Es gibt weitere Einträge – bitte suchen.") }
        } actions: {
            if repo.session?.writes("it") == true, let customer {
                NavLink(Screen.sheetNew(key, label: label, customer: customer), icon: true) { Image(systemName: "plus") }.accessibilityLabel("Neuer Eintrag")
            }
        }
        .searchable(text: $q, prompt: "Suchen")
        .settle(q, into: $search)
        .follow(r, path)
    }
}

struct ArticlesScreen: View {
    @Environment(Repo.self) private var repo
    @State private var r = Remote("/api/v1/artikel?limit=200")
    @State private var more = Remote(nil)
    @State private var q = ""
    @State private var search = ""

    var body: some View {
        let needle = q.trimmingCharacters(in: .whitespaces)
        let rows = (more.json != nil ? more.rows : r.rows).filter {
            needle.isEmpty || ($0.str("number") + " " + $0.str("name") + " " + $0.str("description")).localizedCaseInsensitiveContains(needle)
        }
        Page("Artikel", [r]) {
            if r.json != nil && rows.isEmpty { Muted("Keine Artikel.") }
            ForEach(rows, id: \.rowId) { a in
                NavLink(Screen.sheet("artikel", a.rowId)) {
                    HStack {
                        VStack(alignment: .leading) { Text(a.str("name")); Muted(a.str("number") + " · " + a.str("unit")) }
                        Spacer()
                        Text(Fmt.money(a.int("price_cents")))
                    }
                }
            }
        } actions: {
            if repo.session?.writes("artikel") == true {
                NavLink(Screen.sheetNew("artikel", label: "Neuer Artikel"), icon: true) { Image(systemName: "plus") }.accessibilityLabel("Neuer Artikel")
            }
        }
        .searchable(text: $q, prompt: "Suchen")
        .settle(q, into: $search)
        .follow(more, r.more && search.count >= 2 ? "/api/v1/artikel?limit=200&q=\(Url.enc(search))" : nil)
    }
}

/* ---------- Datenblatt ---------- */

private func writePath(_ art: String, _ id: Int) -> String {
    ["kunden", "ansprechpartner", "artikel", "belege"].contains(art) ? "/api/v1/\(art)/\(id)" : "/api/v1/it/\(art)/\(id)"
}

private let isoDay: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = Calendar(identifier: .gregorian)
    f.dateFormat = "yyyy-MM-dd"
    return f
}()

/// Ein Eingabefeld passend zum Feldtyp aus der Feldbeschreibung.
private struct SheetField: View {
    let f: JSON
    @Binding var value: String
    let error: String?

    var body: some View {
        let label = f.str("label") + (f.bool("required") ? " *" : "")
        VStack(alignment: .leading, spacing: 4) {
            switch f.str("type") {
            case "select": Select(label, f.options(), $value)
            case "bool": Toggle(f.str("label"), isOn: Binding(get: { value == "1" }, set: { value = $0 ? "1" : "0" }))
            case "date":
                HStack {
                    DatePicker(label, selection: Binding(get: { isoDay.date(from: value) ?? Date() }, set: { value = isoDay.string(from: $0) }), displayedComponents: .date)
                        .environment(\.locale, Locale(identifier: "de_DE"))
                    if !value.isEmpty && !f.bool("required") {
                        Button { value = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.borderless)
                    }
                }
                if value.isEmpty { Muted("Kein Datum") }
            case "textarea": TextField(label, text: $value, axis: .vertical).lineLimit(3...8)
            case "email": TextField(label, text: $value).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
            case "tel": TextField(label, text: $value).keyboardType(.phonePad)
            case "url": TextField(label, text: $value).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            case "money", "percent": TextField(label, text: $value).keyboardType(.decimalPad)
            case "int": TextField(label, text: $value).keyboardType(.numberPad)
            default:
                // Seriennummer vom Typenschild mit der Kamera lesen (VisionKit)
                if ["serial", "serial_number", "seriennummer"].contains(f.str("key")) { ScanField(label: label, text: $value) }
                else { TextField(label, text: $value) }
            }
            FieldError(text: error)
        }
    }
}

struct SheetScreen: View {
    let art: String
    let id: Int
    @Environment(Repo.self) private var repo
    @State private var r: Remote
    @State private var editing = false
    @State private var changed: [String: String] = [:]
    @State private var failed: (field: String, message: String)?
    @State private var busy = false

    init(art: String, id: Int) {
        self.art = art
        self.id = id
        _r = State(initialValue: Remote("/api/v1/app/blatt/\(art)/\(id)"))
    }

    var body: some View {
        let d = r.data
        let title = d?.str("title") ?? ""
        Page(title.isEmpty ? "Details" : title, [r]) {
            if let d {
                let fields = d.list("fields")
                Muted(d.str("subtitle") + (d.bool("archived") ? " (archiviert)" : ""))
                if !editing {
                    Section {
                        let filled = fields.filter { !$0.str("display").isEmpty }
                        if filled.isEmpty { Muted("Keine Angaben.") }
                        ForEach(filled, id: \.self) { f in
                            let v = f.str("display")
                            switch f.str("type") {
                            case "tel": Value(f.str("label"), v) { Open.dial(v) }
                            case "email": Value(f.str("label"), v) { Open.mail(v) }
                            case "url" where v.hasPrefix("http"): Value(f.str("label"), v) { Open.url(v) }
                            default: Value(f.str("label"), v)
                            }
                        }
                    }
                } else {
                    Section {
                        ForEach(fields.filter { $0.bool("editable") }, id: \.self) { f in
                            let key = f.str("key")
                            SheetField(f: f, value: Binding(get: { changed[key] ?? f.str("value") }, set: { changed[key] = $0 }),
                                       error: failed?.field == key ? failed?.message : nil)
                        }
                    }
                    Section {
                        BusyButton(title: "Speichern", icon: "checkmark", busy: busy) {
                            var body: JSON = [:]
                            for f in fields { if let v = changed[f.str("key")], v != f.str("value") { body[f.str("key")] = .string(v) } }
                            if body.keys.isEmpty { editing = false; return }
                            perform($busy) {
                                let sent = await repo.send("PATCH", writePath(art, id), body: body, title: d.str("title"))
                                if case .rejected(let m, let field) = sent { failed = (field, m) } else { failed = nil }
                                if report(sent, "Gespeichert.") { editing = false }
                            }
                        }
                        Button("Abbrechen") { editing = false }
                    }
                }
            }
        } actions: {
            if d?.bool("can_write") == true && !editing {
                Button { changed = [:]; failed = nil; editing = true } label: { Image(systemName: "pencil") }.accessibilityLabel("Bearbeiten")
            }
        }
    }
}

struct SheetForm: View {
    let art: String
    let label: String
    let customer: Pick?
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav
    @State private var r: Remote
    @State private var values: [String: String] = [:]
    @State private var failed: (field: String, message: String)?
    @State private var all = false
    @State private var busy = false

    init(art: String, label: String, customer: Pick?) {
        self.art = art
        self.label = label
        self.customer = customer
        _r = State(initialValue: Remote("/api/v1/app/blatt/\(art)/neu" + (customer.map { "?customer_id=\($0.id)" } ?? "")))
    }

    /// Die Artikelnummer vergibt sonst der Server
    private func needed(_ f: JSON) -> Bool { f.bool("required") && !(art == "artikel" && f.str("key") == "number") }

    var body: some View {
        Page(label, [r]) {
            if let fields = r.data?.list("fields").filter({ $0.bool("editable") }) {
                let short = fields.count > 8 && !all
                let shown = short ? fields.enumerated().filter { needed($0.element) || $0.offset < 8 || failed?.field == $0.element.str("key") }.map(\.element) : fields
                let missing = fields.filter { needed($0) && (values[$0.str("key")] ?? $0.str("value")).trimmingCharacters(in: .whitespaces).isEmpty }
                Section {
                    if let customer { Muted(customer.name) }
                    ForEach(shown, id: \.self) { f in
                        let key = f.str("key")
                        SheetField(f: f, value: Binding(get: { values[key] ?? f.str("value") }, set: { values[key] = $0 }), error: failed?.field == key ? failed?.message : nil)
                    }
                    if short { Button("Alle Felder zeigen") { all = true } }
                }
                Section {
                    if !missing.isEmpty { Muted("Noch nötig: " + missing.map { $0.str("label") }.joined(separator: ", ")) }
                    BusyButton(title: "Anlegen", icon: "checkmark", busy: busy) {
                        var body: JSON = [:]
                        for f in fields {
                            let v = (values[f.str("key")] ?? f.str("value")).trimmingCharacters(in: .whitespaces)
                            if !v.isEmpty { body[f.str("key")] = .string(v) }
                        }
                        let path: String
                        switch art {
                        case "kunden", "artikel": path = "/api/v1/\(art)"
                        case "ansprechpartner": path = "/api/v1/kunden/\(customer?.id ?? 0)/ansprechpartner"
                        default:
                            path = "/api/v1/it/\(art)"
                            body["customer_id"] = customer.map { .number(Double($0.id)) } ?? .null
                        }
                        perform($busy) {
                            let sent = await repo.send("POST", path, body: body, title: label)
                            if case .rejected(let m, let field) = sent { failed = (field, m) } else { failed = nil }
                            if report(sent, "Angelegt.") {
                                if case .done(let d) = sent, let id = d?.int("id"), id > 0 { nav.replace(art == "kunden" ? .customer(id) : .sheet(art, id)) } else { nav.back() }
                            }
                        }
                    }
                    .disabled(!missing.isEmpty)
                }
            }
        }
    }
}

/* ---------- Belege ---------- */

/// Anschrift auf dem Beleg: kommt als JSON-Liste von Zeilen.
func recipientLines(_ value: String) -> [String] {
    let lines = (try? JSON(parsing: value))?.strings ?? value.components(separatedBy: .newlines)
    return lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}

private struct DocumentEntry: View {
    let d: JSON
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Muted([Labels.document(d.str("type")), d.str("number"), Fmt.isoDate(d.str("date"))].filter { !$0.isEmpty }.joined(separator: " · "))
                Spacer()
                Badge(text: Labels.documentStatus(d.str("status")), color: statusColor(d.str("status")))
            }
            HStack {
                Text(d.str("subject").isEmpty ? Labels.document(d.str("type")) : d.str("subject")).font(.headline)
                Spacer()
                Text(Fmt.money(d.int("gross_cents"))).font(.headline)
            }
            Muted(recipientLines(d.str("recipient")).first ?? "")
        }
    }
}

struct DocumentsScreen: View {
    let customer: Pick?
    @Environment(Repo.self) private var repo
    @State private var r = Remote(nil)
    @State private var type = ""
    @State private var q = ""
    @State private var search = ""
    @State private var limit = 50

    private var path: String {
        "/api/v1/belege?type=\(type)&limit=\(limit)" + (customer.map { "&customer_id=\($0.id)" } ?? "") + (search.count >= 2 ? "&q=\(Url.enc(search))" : "")
    }

    var body: some View {
        Page(customer.map { "Belege: \($0.name)" } ?? "Belege", [r]) {
            Picker("Art", selection: $type) {
                Text("Alle").tag("")
                Text("Angebote").tag("quote")
                Text("Aufträge").tag("order")
                Text("Rechnungen").tag("invoice")
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            if r.json != nil && r.rows.isEmpty { Muted("Keine Belege.") }
            ForEach(r.rows, id: \.rowId) { d in NavLink(Screen.document(d.rowId)) { DocumentEntry(d: d) } }
            if r.more && limit < 200 { Button("Mehr laden") { limit = min(limit + 50, 200) } }
        } actions: {
            if repo.session?.writes("belege") == true {
                NavLink(Screen.documentNew(customer), icon: true) { Image(systemName: "plus") }.accessibilityLabel("Neuer Entwurf")
            }
        }
        .searchable(text: $q, prompt: "Suchen")
        .settle(q, into: $search)
        .follow(r, path)
    }
}

struct DocumentScreen: View {
    let id: Int
    @Environment(Repo.self) private var repo
    @State private var r: Remote
    @State private var adding = false
    @State private var busy = false

    init(id: Int) {
        self.id = id
        _r = State(initialValue: Remote("/api/v1/belege/\(id)"))
    }

    var body: some View {
        let d = r.data
        Page(d.map { Labels.document($0.str("type")) + " " + ($0.str("number").isEmpty ? "(Entwurf)" : $0.str("number")) } ?? "Beleg", [r]) {
            if let d {
                let draft = d.str("status") == "draft" && repo.session?.writes("belege") == true
                Section {
                    HStack {
                        Text(Fmt.money(d.int("gross_cents"))).font(.title2.weight(.semibold))
                        Spacer()
                        Badge(text: Labels.documentStatus(d.str("status")), color: statusColor(d.str("status")))
                    }
                    Value("Betreff", d.str("subject"))
                    Value("Empfänger:in", recipientLines(d.str("recipient")).joined(separator: "\n"))
                    Value("Datum", Fmt.isoDate(d.str("date")))
                    Value("Fällig", Fmt.isoDate(d.str("due_date")))
                    Value("Gültig bis", Fmt.isoDate(d.str("valid_until")))
                    if d.int("paid_cents") > 0 { Value("Bezahlt", Fmt.money(d.int("paid_cents"))) }
                    Value("Interne Notiz", d.str("internal_note"))
                }
                Section {
                    FileButton(title: "PDF öffnen", path: d.str("pdf_url"), name: (d.str("number").isEmpty ? "Entwurf-\(id)" : d.str("number")) + ".pdf")
                    if draft { NavLink(Screen.sheet("belege", id)) { Label("Bearbeiten", systemImage: "pencil") } }
                    if repo.session?.reads("kunden") == true && d.int("customer_id") > 0 {
                        NavLink(Screen.customer(d.int("customer_id"))) { Label("Kund:in", systemImage: "person") }
                    }
                }
                Section {
                    ForEach(d.list("items"), id: \.self) { i in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack { Text(i.str("title")).font(.subheadline.weight(.semibold)); Spacer(); Text(Fmt.money(i.int("total_cents"))) }
                            Muted("\(i.str("quantity").replacingOccurrences(of: ".", with: ",")) \(i.str("unit")) × \(Fmt.money(i.int("unit_price_cents")))")
                            Muted(i.str("description"))
                        }
                    }
                } header: {
                    HStack {
                        Text("Positionen")
                        Spacer()
                        if draft { Button { adding = true } label: { Image(systemName: "plus") }.accessibilityLabel("Position hinzufügen") }
                    }
                }
            }
        }
        .sheet(isPresented: $adding) {
            ItemDialog { item in
                adding = false
                perform($busy) { report(await repo.send("POST", "/api/v1/belege/\(id)/positionen", body: item, title: "Position: \(item.str("title"))"), "Position hinzugefügt.") }
            }
        }
    }
}

/// Position aus einem Artikel oder frei.
private struct ItemDialog: View {
    let add: (JSON) -> Void
    @Environment(Repo.self) private var repo
    @Environment(\.dismiss) private var dismiss
    @State private var articles = Remote(nil)
    @State private var article = ""
    @State private var title = ""
    @State private var quantity = "1"
    @State private var price = ""

    var body: some View {
        NavigationStack {
            Form {
                if !articles.rows.isEmpty {
                    Select("Artikel", [JsonOption("", "– frei –")] + articles.rows.map { JsonOption($0.str("id"), $0.str("number") + " " + $0.str("name")) }, $article)
                        .onChange(of: article) { _, id in
                            if let a = articles.rows.first(where: { $0.str("id") == id }) {
                                title = a.str("name")
                                price = String(format: "%.2f", Double(a.int("price_cents")) / 100).replacingOccurrences(of: ".", with: ",")
                            }
                        }
                }
                TextField("Bezeichnung", text: $title)
                TextField("Menge", text: $quantity).keyboardType(.decimalPad)
                TextField("Einzelpreis €", text: $price).keyboardType(.decimalPad)
            }
            .navigationTitle("Position")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Hinzufügen") {
                        let q = quantity.trimmingCharacters(in: .whitespaces)
                        let p = price.trimmingCharacters(in: .whitespaces)
                        add(json(("article_id", Int(article).map { JSON.number(Double($0)) }), ("title", .string(title.trimmingCharacters(in: .whitespaces))),
                                 ("quantity", .string(q.isEmpty ? "1" : q)), ("unit_price_cents", p.isEmpty ? nil : .string(p))))
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .follow(articles, repo.session?.reads("artikel") == true ? "/api/v1/artikel?limit=200" : nil)
        }
        .presentationDetents([.medium, .large])
    }
}

struct DocumentForm: View {
    let preset: Pick?
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav
    @State private var type = "quote"
    @State private var customer: Pick?
    @State private var subject = ""
    @State private var items: [JSON] = []
    @State private var adding = false
    @State private var busy = false

    init(preset: Pick?) {
        self.preset = preset
        _customer = State(initialValue: preset)
    }

    var body: some View {
        Form {
            Section { Select("Art", ["quote", "order", "invoice"].map { JsonOption($0, Labels.document($0)) }, $type) }
            CustomerPicker(pick: $customer)
            Section { TextField("Betreff", text: $subject) }
            Section("Positionen") {
                ForEach(Array(items.enumerated()), id: \.offset) { n, i in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(i.str("title"))
                            Muted(i.str("quantity") + " × " + (i.str("unit_price_cents").isEmpty ? "Artikelpreis" : i.str("unit_price_cents") + " €"))
                        }
                        Spacer()
                        Button { items.remove(at: n) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.borderless)
                            .accessibilityLabel("Position entfernen")
                    }
                }
                Button { adding = true } label: { Label("Position hinzufügen", systemImage: "plus") }
            }
            Section {
                BusyButton(title: "Entwurf anlegen", icon: "checkmark", busy: busy) {
                    guard let c = customer else { return }
                    let s = subject.trimmingCharacters(in: .whitespaces)
                    let body = json(("type", .string(type)), ("customer_id", .number(Double(c.id))), ("subject", s.isEmpty ? nil : .string(s)), ("items", .array(items)))
                    perform($busy) {
                        let sent = await repo.send("POST", "/api/v1/belege", body: body, title: "\(Labels.document(type)): \(c.name)")
                        if report(sent, "Entwurf angelegt.") {
                            if case .done(let d) = sent, let id = d?.int("id"), id > 0 { nav.replace(.document(id)) } else { nav.back() }
                        }
                    }
                }
                .disabled(customer == nil)
            } footer: { Text("Festschreiben und Versenden geht in cs.ERP.") }
        }
        .navigationTitle("Neuer Entwurf")
        .sheet(isPresented: $adding) { ItemDialog { items.append($0); adding = false } }
    }
}
