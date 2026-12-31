import SwiftUI
import AppIntents
import Intents
import CsKit

/// Telefon: Wählfeld mit Suche, Favoriten, Anrufliste, „Nicht stören“. Gegenstück: ui/PhoneScreen.kt in cs.ERP (Android).
struct PhoneBookScreen: View {
    @State private var tab: String
    @State private var own = Remote("/api/v1/telefon/apparat")
    @State private var history = Remote(nil)
    @State private var missed = false
    @State private var typed = ""
    @State private var phone = Phone.shared
    @Environment(Repo.self) private var repo

    init(tab: String) { _tab = State(initialValue: tab.isEmpty ? "waehlen" : tab) }

    var body: some View {
        let favorites = own.data?.list("favorites") ?? []
        Page("Telefon", tab == "anrufe" ? [own, history] : [own]) {
            Picker("Ansicht", selection: $tab) { Text("Wählen").tag("waehlen"); Text("Favoriten").tag("favoriten"); Text("Anrufe").tag("anrufe"); Text("Ruhe").tag("ruhe") }
                .pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            if !Phone.on {
                let ready = repo.session?.softphone == true
                Notice(text: ready ? "Anrufe laufen über die Telefon-App dieses Geräts. Mit Ihrer eigenen Nebenstelle telefonieren?" : "Anrufe laufen über die Telefon-App dieses Geräts. Für Ihre eigene Nebenstelle fehlt noch der SIP-Zugang unter „Mein Profil“ in cs.ERP.",
                       action: ready ? "Einschalten" : nil, onAction: { Nav.shared.go(.settings) })
            } else if phone.line == .failed {
                Notice(text: phone.trouble.isEmpty ? "cs.ERP lehnt die Anmeldung zum Telefonieren ab." : phone.trouble, icon: "exclamationmark.triangle", color: .red)
            }
            switch tab {
            case "favoriten":
                ForEach(favorites, id: \.rowId) { f in
                    DialRow(name: f.str("name"), sub: f.str("number")) { Open.dial(f.str("number"), name: f.str("name")) }
                        .swipeActions { Button("Entfernen", systemImage: "star.slash", role: .destructive) { Self.star(f.str("name"), f.str("number"), f) } }
                }
                if own.json != nil && favorites.isEmpty { Muted("Noch keine Favoriten. Der Stern neben einer Nummer merkt sie hier, auch für Ihre anderen Geräte.") }
            case "anrufe":
                Picker("Welche", selection: $missed) { Text("Alle").tag(false); Text("Verpasst").tag(true) }.pickerStyle(.segmented)
                NavLink(Screen.server("/telefon/aufnahmen")) { Label("Aufnahmen", systemImage: "waveform") }
                let rows = history.data?.list("items") ?? []
                ForEach(rows, id: \.rowId) { c in HistoryRow(c: c, favorite: Self.favorite(favorites, c.str("dial"))) }
                if history.json != nil && rows.isEmpty { Muted("Noch keine Anrufe.") }
            case "ruhe":
                if let q = own.data?.obj("quiet") { QuietSettings(q: q) }
            default:
                Dialer(typed: $typed, label: "Anrufen", star: { n, d in AnyView(StarButton(name: n, number: d, favorite: Self.favorite(favorites, d))) }) { number, name in
                    typed = ""
                    Open.dial(number, name: name)
                }
            }
        }
        .toolbar(tab == "waehlen" ? .hidden : .automatic, for: .tabBar)             // Wählfeld und Anrufknopf passen so auf einen Bildschirm
        .follow(history, tab == "anrufe" ? "/api/v1/telefon/verlauf?liste=" + (missed ? "verpasst" : "alle") : nil)
        .onChange(of: phone.talks.isEmpty) { _, none in if none { Task { try? await Task.sleep(nanoseconds: 1_500_000_000); await history.load() } } }   // nach dem Auflegen steht der Anruf in der Liste
    }

    static func digits(_ n: String) -> String { n.filter(\.isNumber).replacingOccurrences(of: "^(00)?49", with: "0", options: .regularExpression) }
    static func favorite(_ list: [JSON], _ number: String) -> JSON? { list.first { digits($0.str("number")) == digits(number) } }
    static func star(_ name: String, _ number: String, _ f: JSON?) {
        perform {
            if let f { _ = try await Repo.shared.direct("DELETE", "/api/v1/telefon/favoriten/\(f.int("id"))") }
            else { _ = try await Repo.shared.direct("POST", "/api/v1/telefon/favoriten", body: ["name": .string(name.isEmpty ? number : name), "number": .string(number)]) }
            Repo.shared.touched()
            CsErpShortcuts.updateAppShortcutParameters()
        }
    }
}

struct StarButton: View {
    let name: String, number: String, favorite: JSON?
    var body: some View {
        if !number.isEmpty {
            Button { PhoneBookScreen.star(name, number, favorite) } label: { Image(systemName: favorite != nil ? "star.fill" : "star").foregroundStyle(favorite != nil ? .yellow : .secondary) }
                .buttonStyle(.borderless).accessibilityLabel(favorite != nil ? "Favorit entfernen" : "Als Favorit merken")
        }
    }
}

private struct DialRow: View {
    let name: String, sub: String
    let act: () -> Void
    var body: some View {
        Button(action: act) {
            HStack(spacing: 12) {
                Image(systemName: "phone.fill").foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) { Text(name).font(.headline); Muted(sub) }
                Spacer(minLength: 0)
            }.contentShape(Rectangle())
        }.foregroundStyle(.primary)
    }
}

/// Wählfeld mit Suche nach Namen und Nummern: Der grüne Knopf wählt die Nummer, ein Treffer wählt sich selbst.
/// Beim Tippen einer Nummer steht der beste Treffer in einer Zeile fester Höhe, damit sich die Tasten nie verschieben.
struct Dialer: View {
    @Binding var typed: String
    let label: String
    var star: (String, String) -> AnyView = { _, _ in AnyView(EmptyView()) }
    let call: (String, String) -> Void
    @State private var query = ""
    @State private var found = Remote(nil)
    /// Alle Treffer statt des Tastenfelds, auf Wunsch bis zur nächsten Eingabe
    @State private var all = false
    @ScaledMetric private var line = 32.0
    @ScaledMetric private var slot = 46.0

    private static let keys = [("1", ""), ("2", "ABC"), ("3", "DEF"), ("4", "GHI"), ("5", "JKL"), ("6", "MNO"), ("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ"), ("*", ""), ("0", "+"), ("#", "")]
    static func isNumber(_ s: String) -> Bool { s.contains(where: \.isNumber) && s.allSatisfy { "0123456789 +*#()/.-".contains($0) } }

    var body: some View {
        let pad = (typed.trimmingCharacters(in: .whitespaces).isEmpty || Self.isNumber(typed)) && !all
        let hits = typed.trimmingCharacters(in: .whitespaces).count >= 2 ? found.data?.list("items") ?? [] : []
        Section {
            HStack {
                TextField("Name oder Nummer", text: $typed).font(.title3).autocorrectionDisabled().submitLabel(.search)
                Button { typed = String(typed.dropLast()) } label: { Image(systemName: "delete.left") }.buttonStyle(.borderless).disabled(typed.isEmpty).accessibilityLabel("Letztes Zeichen löschen")
            }.frame(height: line)
            if pad {
                HStack {
                    if let h = hits.first {
                        Button { call(h.str("dial"), h.str("name")) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(h.str("name")).font(.headline).lineLimit(1)
                                Text([h.str("number"), h.str("sub")].filter { !$0.isEmpty }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.borderless).foregroundStyle(.primary)
                        if hits.count > 1 { Button("\(hits.count - 1) weitere") { all = true }.buttonStyle(.borderless).font(.footnote).lineLimit(1).fixedSize() }
                    } else { Color.clear.accessibilityHidden(true) }
                }.frame(height: slot).clipped()
            } else {
                ForEach(Array(hits.prefix(25).enumerated()), id: \.offset) { _, h in
                    HStack {
                        DialRow(name: h.str("name"), sub: [h.str("sub"), h.str("number")].filter { !$0.isEmpty }.joined(separator: " · ")) { call(h.str("dial"), h.str("name")) }.buttonStyle(.borderless)
                        star(h.str("name"), h.str("dial"))
                    }
                }
            }
            if !pad && hits.isEmpty && found.json != nil && !found.loading { Muted("Nichts gefunden.") }
        }
        .settle(typed, into: $query)
        .onChange(of: typed) { all = false }
        .follow(found, query.count >= 2 ? "/api/v1/telefon/ziele?q=" + Url.enc(query) : nil)
        if pad {
            VStack(spacing: 10) {
                ForEach(0..<4, id: \.self) { row in
                    HStack(spacing: 22) {
                        ForEach(Self.keys[(row * 3)..<(row * 3 + 3)], id: \.0) { k, sub in
                            VStack(spacing: 0) { Text(k).font(.title); if !sub.isEmpty { Text(sub).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary) } }
                                .frame(width: 70, height: 70).background(.quaternary, in: Circle()).contentShape(Circle())
                                .onTapGesture { typed += k; Haptic.tap() }.onLongPressGesture { typed += k == "0" ? "+" : k }
                                .accessibilityElement().accessibilityLabel("Taste \(k)").accessibilityAddTraits(.isButton)
                        }
                    }
                }
                Button { call(typed.trimmingCharacters(in: .whitespaces), "") } label: { Image(systemName: "phone.fill").font(.title2).foregroundStyle(.white).frame(width: 72, height: 72).background(.green, in: Circle()) }
                    .buttonStyle(.plain).disabled(!Self.isNumber(typed)).opacity(Self.isNumber(typed) ? 1 : 0.4).accessibilityLabel(label).padding(.top, 6)
            }
            .frame(maxWidth: .infinity).listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
    }
}

private struct HistoryRow: View {
    let c: JSON
    let favorite: JSON?

    var body: some View {
        let missed = c.str("status") == "missed", back = c.bool("called_back"), number = c.str("number")
        let name = c.str("name").isEmpty ? number.isEmpty ? "Rufnummer unterdrückt" : number : c.str("name")
        let state = missed ? back ? "verpasst, zurückgerufen" : "verpasst" : c.str("status") == "unanswered" ? "nicht erreicht" : c["duration"].isNull ? "" : Self.time(c.int("duration"))
        HStack(spacing: 12) {
            Image(systemName: c.str("direction") == "out" ? "phone.arrow.up.right" : missed ? "phone.arrow.down.left.fill" : "phone.arrow.down.left").foregroundStyle(missed && !back ? Color.red : .accentColor).frame(width: 26)
            Button { Open.dial(c.str("dial"), name: c.str("name")) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.headline).foregroundStyle(missed && !back ? Color.red : .primary)
                    Muted([c.str("when"), state, c.str("name").isEmpty ? "" : number].filter { !$0.isEmpty }.joined(separator: " · "))
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.disabled(c.str("dial").isEmpty)
            if !c.str("recording").isEmpty { Button { Nav.shared.go(.server(c.str("recording"))) } label: { Image(systemName: "waveform") }.accessibilityLabel("Aufnahme öffnen") }
            let parts = c.str("url").split(separator: "/")
            if parts.count == 2, parts[0] == "kunden", let id = Int(parts[1]), Repo.shared.session?.reads("kunden") == true {
                Button { Nav.shared.go(.customer(id)) } label: { Image(systemName: "building.2") }.accessibilityLabel("Eintrag öffnen")
            }
            StarButton(name: c.str("name"), number: c.str("dial"), favorite: favorite)
        }.buttonStyle(.borderless)
    }

    static func time(_ s: Int) -> String { s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60) }
}

private struct QuietSettings: View {
    let q: JSON
    @State private var busy = false

    private func set(_ v: JSON) {
        perform($busy) { _ = try await Repo.shared.direct("PATCH", "/api/v1/telefon/ruhe", body: v); Repo.shared.touched() }
    }

    var body: some View {
        let days = q.str("days"), from = q.str("from").isEmpty ? "08:00" : q.str("from"), to = q.str("to").isEmpty ? "18:00" : q.str("to")
        let now = q.bool("forever") ? "-1" : q.str("until").isEmpty ? "0" : "nicht stören bis " + q.str("until")
        Section {
            Toggle("Dieses Gerät klingelt nicht", isOn: Binding(get: { q.bool("device") }, set: { set(["device": .bool($0)]) }))
            Select("Alle meine Geräte", [JsonOption("0", "klingeln"), JsonOption("30", "30 Min. nicht stören"), JsonOption("60", "1 Std. nicht stören"), JsonOption("240", "4 Std. nicht stören"), JsonOption("-1", "nicht stören, bis ich es ausschalte")],
                   Binding(get: { now }, set: { if let m = Double($0) { set(["minutes": .number(m)]) } }))
        } header: { Text("Nicht stören") }
        Section {
            Toggle("Nur zu festen Zeiten klingeln", isOn: Binding(get: { !days.isEmpty }, set: { set(["days": .string($0 ? "12345" : ""), "from": .string(from), "to": .string(to)]) }))
            if !days.isEmpty {
                HStack(spacing: 4) {
                    ForEach(Array(["Mo", "Di", "Mi", "Do", "Fr", "Sa", "So"].enumerated()), id: \.offset) { i, name in
                        let k = String(i + 1), on = days.contains(k)
                        Button { set(["days": .string(on ? days.replacingOccurrences(of: k, with: "") : days + k), "from": .string(from), "to": .string(to)]) } label: {
                            Text(name).font(.footnote.weight(.medium)).frame(maxWidth: .infinity, minHeight: 38).foregroundStyle(on ? Color.white : .primary)
                                .background(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                clock("von", from) { set(["days": .string(days), "from": .string($0), "to": .string(to)]) }
                clock("bis", to) { set(["days": .string(days), "from": .string(from), "to": .string($0)]) }
            }
        } footer: { Text("Gilt für alle Ihre Geräte.") }
        .disabled(busy)
    }

    private func clock(_ label: String, _ value: String, _ done: @escaping (String) -> Void) -> some View {
        let p = value.split(separator: ":").compactMap { Int($0) }
        let date = Time.calendar.date(bySettingHour: p.first ?? 8, minute: p.count > 1 ? p[1] : 0, second: 0, of: Date()) ?? Date()
        return DatePicker(label, selection: Binding(get: { date }, set: { done(Fmt.time($0)) }), displayedComponents: .hourAndMinute).environment(\.timeZone, Time.calendar.timeZone)
    }
}

// MARK: Siri, Kurzbefehle und die Anrufliste von iOS

/// Favorit als Auswahl in Kurzbefehlen und für Siri
struct FavoriteEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Favorit"
    static let defaultQuery = FavoriteQuery()
    let id: String                                                               // Rufnummer
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(id)") }
}

struct FavoriteQuery: EntityStringQuery {
    @MainActor private func all() async -> [FavoriteEntity] {
        guard Repo.shared.signedIn else { return [] }
        let path = "/api/v1/telefon/apparat"
        if Repo.shared.cached(path) == nil { _ = try? await Repo.shared.fetch(path) }
        return (Repo.shared.cached(path)?.0["data"].list("favorites") ?? []).map { FavoriteEntity(id: $0.str("number"), name: $0.str("name")) }
    }
    func entities(for ids: [String]) async throws -> [FavoriteEntity] { await all().filter { ids.contains($0.id) } }
    func entities(matching text: String) async throws -> [FavoriteEntity] { await all().filter { $0.name.localizedCaseInsensitiveContains(text) } }
    func suggestedEntities() async throws -> [FavoriteEntity] { await all() }
}

struct CallFavoriteIntent: AppIntent {
    static let title: LocalizedStringResource = "Favorit anrufen"
    static let openAppWhenRun = true
    @Parameter(title: "Favorit") var favorite: FavoriteEntity

    @MainActor func perform() async throws -> some IntentResult {
        Open.dial(favorite.id, name: favorite.name)
        return .result()
    }
}

extension View {
    /// Tipp auf einen Anruf in der Anrufliste von iOS oder auf „anrufen“ in Kontakte
    func callsFromIOS() -> some View {
        onContinueUserActivity("INStartCallIntent") { act in
            guard Repo.shared.session != nil, let person = (act.interaction?.intent as? INStartCallIntent)?.contacts?.first, let number = person.personHandle?.value else { return }
            Open.dial(number, name: person.displayName == number ? "" : person.displayName)
        }
    }
}
