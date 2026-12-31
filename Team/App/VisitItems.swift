import SwiftUI
import CsKit

/// Material und Leistungen aus den Artikeln (cs.ERP → Artikel) am Einsatz. Erfassen und Entfernen nur während des laufenden
/// Einsatzes; beim Abrechnen kommen die Positionen mit Menge und Notiz in den Rechnungsentwurf (wie VisitItems in cs.ERP (Android)).
struct VisitItems: View {
    let a: JSON
    @Environment(Repo.self) private var repo
    @State private var r: Remote
    @State private var found = Remote(nil)
    @State private var query = ""
    @State private var search = ""
    @State private var chosen: JSON?
    @State private var qty = "1"
    @State private var note = ""
    @State private var error: String?
    @State private var busy = false

    init(a: JSON) {
        self.a = a
        _r = State(initialValue: Remote("/api/v1/termine/\(a.int("id"))/positionen"))
    }

    var body: some View {
        let id = a.int("id")
        let items = r.data?.list("items") ?? []
        let editable = (r.data.map { $0.bool("editable") } ?? a.bool("items_editable")) && repo.session?.writes("termine") == true
        Section("Material und Leistungen") {
            if items.isEmpty { Muted(r.loading ? "Wird geladen …" : "Noch keine Positionen.") }
            ForEach(items, id: \.self) { i in
                HStack {
                    VStack(alignment: .leading) {
                        Text("\(i.str("quantity_text")) \(i.str("unit")) × \(i.str("name"))")
                        Muted([i.str("number"), i.str("note")].filter { !$0.isEmpty }.joined(separator: " · "))
                    }
                    Spacer()
                    if editable {
                        Button(role: .destructive) {
                            perform($busy) {
                                let sent = await repo.send("DELETE", "/api/v1/termine/\(id)/positionen/\(i.int("id"))", body: json(), title: "Position entfernen: \(i.str("name"))")
                                _ = report(sent, "Position entfernt.")
                                await r.load()
                            }
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Position entfernen")
                    }
                }
            }
            if editable {
                if let article = chosen {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(article.str("name"))
                            Muted("\(article.str("number")) · \(Fmt.money(article.int("price_cents"))) / \(article.str("unit"))")
                        }
                        Spacer()
                        Button { chosen = nil } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Anderen Artikel wählen")
                    }
                    TextField("Menge (\(article.str("unit")))", text: $qty).keyboardType(.decimalPad)
                    if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                    TextField("Notiz (optional)", text: $note)
                    BusyButton(title: "Hinzufügen", icon: "plus", busy: busy) {
                        let amount = qty.trimmingCharacters(in: .whitespaces)
                        perform($busy) {
                            let sent = await repo.send("POST", "/api/v1/termine/\(id)/positionen",
                                body: json(("article_id", .number(Double(article.int("id")))), ("quantity", .string(amount)), ("note", .string(note.trimmingCharacters(in: .whitespaces)))),
                                title: "Position: \(article.str("name"))")
                            if case .rejected(let message, _) = sent { error = message }
                            if report(sent, "\(amount) \(article.str("unit")) \(article.str("name")) hinzugefügt.") {
                                chosen = nil; query = ""; qty = "1"; note = ""; error = nil
                            }
                            await r.load()
                        }
                    }
                    .disabled(qty.trimmingCharacters(in: .whitespaces).isEmpty)
                } else {
                    TextField("Artikel suchen (Nummer oder Bezeichnung)", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    ForEach(Array(found.rows.prefix(15)), id: \.self) { art in
                        Button {
                            chosen = art; qty = "1"; note = ""; error = nil
                        } label: {
                            HStack {
                                VStack(alignment: .leading) { Text(art.str("name")); Muted(art.str("number") + " · " + art.str("unit")) }
                                Spacer()
                                Text(Fmt.money(art.int("price_cents")))
                            }
                        }
                    }
                    if search.count >= 2 && found.json != nil && found.rows.isEmpty { Muted("Kein Artikel gefunden.") }
                }
            }
        }
        .settle(query, into: $search)
        .follow(found, editable && chosen == nil && search.count >= 2 ? "/api/v1/termine/\(id)/artikel?q=\(Url.enc(search))" : nil)
        .task(id: repo.version) { await r.load() }
    }
}
