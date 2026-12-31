import SwiftUI
import UniformTypeIdentifiers
import CsKit

/**
 Seiten (Einkauf, Tools), die cs.ERP fertig beschriftet liefert (Aufbau: src/Controller/Api/Sections.php in cs.ERP; Gegenstück: ui/Server.kt in
 cs.ERP (Android)). Die App zeigt sie an, ohne ihren Inhalt zu kennen; Rechte und Knöpfe bestimmt der Server. Aktionen gehen sofort an den
 Server und nie in die Warteschlange: Eine Bestellung darf nicht Stunden später von selbst rausgehen.
 */
struct ServerPageScreen: View {
    let start: ServerRef
    @State private var query: [String: String]
    @State private var typed: String
    @State private var r = Remote(nil)
    @State private var busy = false
    @State private var asked: AskedAction?

    init(ref: String) {
        let s = ServerRef(ref)
        start = s
        _query = State(initialValue: s.query)
        _typed = State(initialValue: s.query["q"] ?? "")
    }

    var body: some View {
        let d = r.data
        let title = d?.str("title") ?? ""
        Page(title.isEmpty ? "Laden …" : title, [r]) {
            if let d {
                head(d)
                ForEach(Array(d.list("sections").enumerated()), id: \.offset) { _, s in ServerSection(s: s, busy: busy, run: run) }
            }
        }
        .follow(r, "/api/v1" + ServerRef.build(start.path, query))
        .sheet(item: $asked) { a in
            NavigationStack { ActionSheet(a: a.action) { fields, files in asked = nil; send(a.action, fields, files) } }
        }
    }

    @ViewBuilder private func head(_ d: JSON) -> some View {
        let tabs = d.list("tabs")
        if !tabs.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(tabs, id: \.self) { t in
                        BusyButton(title: t.str("label"), icon: "circle.grid.2x2", prominent: t.bool("current")) { if !t.bool("current") { Nav.shared.replace(.server(t.str("ref"))) } }
                    }
                }
            }
        }
        Muted(d.str("subtitle"))
        if !d.str("image").isEmpty { ServerImage(path: d.str("image")).frame(maxHeight: 220) }
        if d.bool("search") {
            HStack {
                TextField("Suchen", text: $typed).submitLabel(.search).onSubmit { change("q", typed) }
                Button { change("q", typed) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless).accessibilityLabel("Suche starten")
            }
        }
        ForEach(d.list("filter"), id: \.self) { f in
            Select(f.str("label"), f.options(), Binding(get: { query[f.str("key")] ?? f.str("value") }, set: { change(f.str("key"), $0) }))
        }
        let tiles = d.list("tiles")
        if !tiles.isEmpty {
            Section {
                ForEach(tiles, id: \.self) { t in
                    let go = tileRef(t)
                    Value(t.str("label"), [t.str("value"), t.str("note")].filter { !$0.isEmpty }.joined(separator: " · "), action: go.map { g in { ServerLink.open(g) } })
                }
            }
        }
        let actions = ServerLink.usable(d.list("actions"))
        if !actions.isEmpty { Section { ActionButtons(actions: actions, busy: busy, run: run) } }
    }

    private func tileRef(_ t: JSON) -> String? {
        if !t.str("ref").isEmpty { return t.str("ref") }
        guard let q = t.obj("query") else { return nil }
        return ServerRef.build(start.path, Dictionary(uniqueKeysWithValues: q.keys.map { ($0, q.str($0)) }))
    }

    private func change(_ key: String, _ value: String) {
        var q = query
        q["seite"] = nil
        let v = value.trimmingCharacters(in: .whitespaces)
        q[key] = v.isEmpty ? nil : v
        query = q
    }

    private func run(_ a: JSON) {
        if !a.str("url").isEmpty { Open.url(a.str("url")) }
        else if !a.str("ref").isEmpty { ServerLink.open(a.str("ref")) }
        else if !a.str("confirm").isEmpty || a.bool("upload") || !a.list("fields").isEmpty { asked = AskedAction(action: a) }
        else { send(a, [:], []) }
    }

    private func send(_ a: JSON, _ fields: [String: String], _ files: [URL]) {
        perform($busy) {
            var body = a.obj("body") ?? [:]
            for (k, v) in fields { body[k] = .string(v) }
            let answer = try await Repo.shared.action(a.str("method").isEmpty ? "POST" : a.str("method"), a.str("path"), body: body, files: files)["data"]
            Haptic.success()
            say(answer.str("message").isEmpty ? "Erledigt." : answer.str("message"))
            // Gelöschtes gibt es nicht mehr: von seiner eigenen Seite zurück
            if a.str("method") == "DELETE" && a.str("path") == "/api/v1" + start.path { Nav.shared.back() }
            Repo.shared.touched()
            if answer.str("url").hasPrefix("/") { ServerLink.open(answer.str("url")) }
        }
    }
}

private struct AskedAction: Identifiable {
    let id = UUID()
    let action: JSON
}

@MainActor
enum ServerLink {
    /// Verweis aus einer Server-Seite: was die App selbst kann, öffnet sie selbst, den Rest zeigt der Browser.
    static func open(_ ref: String) {
        let r = ServerRef(ref)
        let id = r.parts.count > 1 ? Int(r.parts[1]) : nil
        let s = Repo.shared.session
        switch r.parts.first ?? "" {
        case "einkauf", "tools": Nav.shared.go(.server(ref))
        case "it" where ref.hasPrefix("/it/scans/"): Nav.shared.go(.server(ref))
        case "telefon": Nav.shared.go(ref.hasPrefix("/telefon/aufnahmen") ? .server(ref) : .phone("anrufe"))
        case "tickets" where id != nil && s?.reads("tickets") == true: Nav.shared.go(.ticket(id!))
        case "kunden" where id != nil && s?.reads("kunden") == true: Nav.shared.go(.customer(id!))
        case "belege" where id != nil && s?.reads("belege") == true: Nav.shared.go(.document(id!))
        case "artikel": Nav.shared.go(.articles)
        default: Open.url(Repo.shared.store.server + ref)
        }
    }

    static func target(_ x: JSON) -> (() -> Void)? {
        let ref = x.str("ref"), url = x.str("url")
        if !ref.isEmpty { return { open(ref) } }
        if url.hasPrefix("https://") || url.hasPrefix("http://") { return { Open.url(url) } }
        return nil
    }

    /// Shops (OCI) geben den Warenkorb an die Sitzung im Browser zurück: nur am Computer.
    static func usable(_ actions: [JSON]) -> [JSON] { actions.filter { !$0.bool("browser") && !$0.str("ref").hasPrefix("/einkauf/oci/") } }

    static func color(_ level: String) -> Color {
        switch level {
        case "error": return .red
        case "warning": return .orange
        case "ok": return .green
        case "muted": return .secondary
        default: return .primary
        }
    }
}

private struct ServerSection: View {
    let s: JSON
    let busy: Bool
    let run: (JSON) -> Void

    var body: some View {
        Section {
            ForEach(s["hints"].strings.filter { !$0.isEmpty }, id: \.self) { Notice(text: $0, icon: "exclamationmark.triangle", color: .orange) }
            if s.str("text_level") == "muted" { Muted(s.str("text")) }
            else if !s.str("text").isEmpty { Text(s.str("text")).foregroundStyle(s.str("text_level") == "plain" ? .primary : ServerLink.color(s.str("level"))) }
            if let f = s.obj("form") { InlineForm(a: f) }
            ForEach(s.list("facts"), id: \.self) { f in Value(f.str("label"), f.str("value"), action: ServerLink.target(f)) }
            let actions = ServerLink.usable(s.list("actions"))
            if !actions.isEmpty { ActionButtons(actions: actions, busy: busy, run: run) }
            Group {
                if !s.str("pre").isEmpty { Pre(s.str("pre")) }
                if !s.list("ladder").isEmpty { Ladder(hosts: s.list("hosts"), steps: s.list("ladder")) }
            }
            let columns = s["columns"].strings
            let rows = s.list("rows")
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in ServerRow(columns: columns, row: row, busy: busy, run: run) }
            if rows.isEmpty { Muted(s.str("empty")) }
        } header: {
            if !s.str("title").isEmpty { Text(s.str("title")) }
        }
        if s.str("generator") == "passwort" { PasswordTool() }
    }
}

/// Tabellenzeile: die erste Spalte als Überschrift, die übrigen mit Bezeichnung darunter.
private struct ServerRow: View {
    let columns: [String]
    let row: JSON
    let busy: Bool
    let run: (JSON) -> Void

    var body: some View {
        let cells = row.list("cells")
        VStack(alignment: .leading, spacing: 8) {
            if let head = cells.first {
                HStack(alignment: .top, spacing: 12) {
                    if !row.str("image").isEmpty { ServerImage(path: row.str("image")).frame(width: 56, height: 56) }
                    VStack(alignment: .leading, spacing: 2) {
                        if let go = ServerLink.target(head) {
                            Button(action: go) { Text(head.str("text")).font(.headline).multilineTextAlignment(.leading) }.buttonStyle(.borderless)
                        } else {
                            Text(head.str("text")).font(.headline).foregroundStyle(ServerLink.color(head.str("level")))
                        }
                        Muted(head.str("note"))
                    }
                }
            }
            ForEach(Array(cells.enumerated()).filter { $0.offset > 0 && !["", "–"].contains($0.element.str("text")) }, id: \.offset) { n, c in
                VStack(alignment: .leading, spacing: 0) {
                    Value(n < columns.count ? columns[n] : "", c.str("text"), action: ServerLink.target(c))
                    Muted(c.str("note"))
                }
            }
            let all = row.list("actions")
            let actions = ServerLink.usable(all)
            if !actions.isEmpty { ActionButtons(actions: actions, busy: busy, run: run) }
            else if !all.isEmpty { Muted("Diesen Shop öffnen Sie in cs.ERP am Computer.") }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
    }
}

private struct ActionButtons: View {
    let actions: [JSON]
    let busy: Bool
    let run: (JSON) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(actions, id: \.self) { a in
                if a.has("checked") {
                    Toggle(a.str("label"), isOn: Binding(get: { a.bool("checked") }, set: { _ in run(a) })).disabled(busy)
                } else if !a.str("play").isEmpty {
                    SoundButton(a: a)
                } else if !a.str("file").isEmpty {
                    FileButton(title: a.str("label"), path: a.str("path"), name: a.str("file"))
                } else {
                    BusyButton(title: a.str("label"), icon: Self.icon(a.str("key")), busy: busy, prominent: a.str("key") == "buy", tint: a.str("method") == "DELETE" ? .red : nil) { run(a) }
                }
            }
        }
    }

    private static func icon(_ key: String) -> String {
        switch key {
        case "add": return "plus"
        case "edit": return "pencil"
        case "delete": return "trash"
        case "buy": return "cart"
        case "ok": return "checkmark"
        case "undo": return "arrow.uturn.backward"
        case "refresh": return "arrow.clockwise"
        case "upload": return "square.and.arrow.up"
        case "archive": return "shippingbox"
        case "up": return "chevron.left"
        case "down": return "chevron.right"
        default: return "arrow.right"
        }
    }
}

/// Rückfrage, Formular oder Dateiauswahl vor einer Aktion.
private struct ActionSheet: View {
    let a: JSON
    let done: ([String: String], [URL]) -> Void
    @State private var values: [String: String]
    @State private var files: [URL] = []
    @Environment(\.dismiss) private var dismiss

    init(a: JSON, done: @escaping ([String: String], [URL]) -> Void) {
        self.a = a
        self.done = done
        _values = State(initialValue: Dictionary(a.list("fields").map { ($0.str("key"), $0.str("value")) }, uniquingKeysWith: { _, b in b }))
    }

    var body: some View {
        let fields = a.list("fields")
        Form {
            if !a.str("confirm").isEmpty { Text(a.str("confirm")) }
            ForEach(fields, id: \.self) { f in
                ActionField(f: f, value: Binding(get: { values[f.str("key")] ?? "" }, set: { values[f.str("key")] = $0 }))
            }
            if a.bool("upload") { AttachmentPicker(files: $files) }
        }
        .navigationTitle(a.str("label"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(a.str("submit").isEmpty ? a.str("label") : a.str("submit"), role: a.str("method") == "DELETE" ? .destructive : nil) {
                    if let f = fields.first(where: { $0.bool("required") && (values[$0.str("key")] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }) { say("Bitte ausfüllen: " + f.str("label")) }
                    else if a.bool("upload") && files.count != 1 { say("Bitte genau eine Datei wählen.") }
                    else { done(values, files) }
                }
            }
        }
        .presentationDetents(fields.isEmpty && !a.bool("upload") ? [.medium] : [.large])
    }
}

struct ActionField: View {
    let f: JSON
    @Binding var value: String
    @State private var pick: Pick?

    init(f: JSON, value: Binding<String>) {
        self.f = f
        _value = value
        let id = Int(value.wrappedValue) ?? 0
        _pick = State(initialValue: f.str("type") == "customer" && id > 0 ? Pick(id: id, name: f.str("display")) : nil)
    }

    var body: some View {
        let label = f.str("label") + (f.bool("required") && f.str("type") != "bool" ? " *" : "")
        VStack(alignment: .leading, spacing: 4) {
            switch f.str("type") {
            case "select": Select(label, f.options(), $value)
            case "bool": Toggle(f.str("label"), isOn: Binding(get: { value == "1" }, set: { value = $0 ? "1" : "0" }))
            case "multi":
                Muted(label)
                ForEach(f.options(), id: \.value) { o in
                    Toggle(o.label, isOn: Binding(get: { chosen.contains(o.value) }, set: { on in value = (on ? chosen + [o.value] : chosen.filter { $0 != o.value }).joined(separator: "\n") }))
                }
            case "customer":
                Muted(label)
                CustomerPicker(pick: $pick).onChange(of: pick) { _, p in value = p.map { String($0.id) } ?? "" }
                if pick != nil { Button("Auswahl leeren") { pick = nil }.buttonStyle(.borderless) }
            case "textarea": caption(label); TextField(label, text: $value, axis: .vertical).lineLimit(3...8)
            case "password": SecureField(label, text: $value)
            case "number", "int": caption(label); TextField(label, text: $value).keyboardType(.numberPad)
            case "money", "percent": caption(label); TextField(label, text: $value).keyboardType(.decimalPad)
            default: caption(label); TextField(label, text: $value)
            }
            Muted(f.str("help"))
        }
    }

    private var chosen: [String] { value.split(separator: "\n").map(String.init) }
    private func caption(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(.secondary) }
}

/// Bild vom eigenen Server (mit Anmeldung geladen); fehlt es, bleibt der Platz leer.
private struct ServerImage: View {
    let path: String
    @State private var image: UIImage?

    var body: some View {
        Group { if let image { Image(uiImage: image).resizable().scaledToFit() } else { Color.clear } }
            .accessibilityHidden(true)
            .task(id: path) { image = (try? await Repo.shared.bytes(path)).flatMap(UIImage.init(data:)) }
    }
}
