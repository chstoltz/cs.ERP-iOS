import CarPlay
import CsKit

/**
 CarPlay (Kategorien „Driving Task“ und „EV Charging“): nur Apples Vorlagen, keine eigene Karte.
 Reiter „Telefon“ (mit eigener Nebenstelle): verpasste Anrufe, Favoriten, Kund:innen der nächsten Einsätze, letzte Anrufe; Tippen ruft an.
 Klingeln, Annehmen und Auflegen zeigt CarPlay selbst (CallKit).
 Reiter „Einsatz“: nächster eigener Termin mit Anrufen, Navigieren (übergibt an Apple Karten) und „Ich verspäte mich“.
 Reiter „Ladesäulen“: freie Ladesäulen im Umkreis des Einsatzorts als Liste über die volle Breite (cs.ERP, nur mit verknüpftem
 Dienstwagen), alle fünf Minuten neu oder sofort per Knopf oben links; Tippen zeigt Ladepunkte, Stecker und Leistung mit „Navigieren“.
 */
final class CarPlayScene: UIResponder, CPTemplateApplicationSceneDelegate {
    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController) {
        MainActor.assumeIsolated { CarDisplay.shared.connect(scene, interfaceController) }
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        MainActor.assumeIsolated { CarDisplay.shared.disconnect() }
    }
}

@MainActor
final class CarDisplay: NSObject {
    static let shared = CarDisplay()

    private var scene: CPTemplateApplicationScene?
    private var ui: CPInterfaceController?
    private var loop: Task<Void, Never>?
    private let visit = CPInformationTemplate(title: "Nächster Einsatz", layout: .leading, items: [], actions: [])
    private let chargers = CPListTemplate(title: "Ladesäulen", sections: [])
    private let calls = CPListTemplate(title: "Telefon", sections: [])
    /// Geöffnete Ladesäule (Schlüssel aus den Koordinaten), wird bei jedem Neuladen mit aktualisiert
    private var detail: (template: CPInformationTemplate, key: String)?
    /// Termin, für den die Ladesäulen geladen wurden (nicht bei jeder Aktualisierung neu fragen)
    private var chargersFor = 0
    private var chargersAt = Date.distantPast
    private var shown: JSON?

    private static let path = "/api/v1/einsatz"

    func connect(_ scene: CPTemplateApplicationScene, _ ui: CPInterfaceController) {
        self.scene = scene
        self.ui = ui
        visit.tabTitle = "Einsatz"
        visit.tabImage = UIImage(systemName: "person.crop.circle")
        chargers.tabTitle = "Ladesäulen"
        chargers.tabImage = UIImage(systemName: "bolt.car")
        // Oben links: Ladesäulen sofort neu laden (sonst alle fünf Minuten)
        chargers.leadingNavigationBarButtons = [CPBarButton(image: UIImage(systemName: "arrow.clockwise") ?? UIImage()) { _ in
            Task { @MainActor in await CarDisplay.shared.reloadChargers() }
        }]
        calls.tabTitle = "Telefon"
        calls.tabImage = UIImage(systemName: "phone")
        calls.emptyViewTitleVariants = ["Wird geladen …"]
        ui.setRootTemplate(CPTabBarTemplate(templates: Phone.on ? [visit, calls, chargers] : [visit, chargers]), animated: false, completion: nil)
        chargersFor = 0
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }

    func disconnect() {
        loop?.cancel()
        loop = nil
        scene = nil
        ui = nil
        shown = nil
        detail = nil
    }

    // MARK: Daten

    /// Aus dem Zwischenspeicher zeigen, ist er älter als zwei Minuten, vorher neu laden.
    private func refresh() async {
        let repo = Repo.shared
        guard let s = repo.session, s.reads("termine") else {
            show(nil, message: repo.session == nil ? "Bitte zuerst in der App auf dem iPhone anmelden." : "CarPlay gibt es nur für Mitarbeiter:innen.")
            return
        }
        if (repo.cached(Self.path)?.1 ?? .distantPast) < Date().addingTimeInterval(-120) {
            _ = try? await repo.fetch(Self.path)
        }
        let rows = (repo.cached(Self.path)?.0.list("data") ?? []).map(repo.overlay)
        let next = NextVisit.upcoming(rows, customer: false, userId: s.userId, limit: 1).first
        let a = next.flatMap { n in rows.first { $0.int("id") == n.id } }
        show(a, message: "Heute und morgen keine Einsätze mehr.")
        if Phone.on { await loadCalls(rows) }
        await loadChargers(a)
    }

    // MARK: Telefon

    private static let line = "/api/v1/telefon/apparat", history = "/api/v1/telefon/verlauf?liste="

    private func loadCalls(_ visits: [JSON]) async {
        let repo = Repo.shared
        for p in [Self.line, Self.history + "verpasst", Self.history + "alle"] { _ = try? await withTimeout(10) { try await repo.fetch(p) } }
        guard ui != nil else { return }
        func rows(_ p: String, _ key: String) -> [JSON] { repo.cached(p)?.0["data"].list(key) ?? [] }
        func item(_ name: String, _ sub: String, _ number: String, _ icon: String) -> CPListItem? {
            guard !number.isEmpty else { return nil }
            let i = CPListItem(text: name.isEmpty ? number : name, detailText: sub, image: UIImage(systemName: icon))
            i.handler = { [weak self] _, done in
                Task { @MainActor in self?.call(number, name); done() }
            }
            return i
        }
        // Während der Fahrt zeigt CarPlay nur wenige Einträge: das Wichtigste zuerst
        let missed = rows(Self.history + "verpasst", "items").filter { !$0.bool("called_back") }.prefix(5).compactMap { item($0.str("name"), $0.str("when"), $0.str("dial"), "phone.arrow.down.left") }
        let favorites = rows(Self.line, "favorites").prefix(12).compactMap { item($0.str("name"), $0.str("number"), $0.str("number"), "star.fill") }
        var seen = Set<String>()
        let customers = visits.filter { !$0.str("customer_phone").isEmpty && seen.insert($0.str("customer_phone")).inserted }.prefix(8)
            .compactMap { item($0.str("customer_name"), $0.time("start").map { "\(Fmt.day($0)), \(Fmt.time($0)) Uhr" } ?? "", $0.str("customer_phone"), "building.2") }
        let recent = rows(Self.history + "alle", "items").prefix(10).compactMap { item($0.str("name"), $0.str("when"), $0.str("dial"), $0.str("direction") == "out" ? "phone.arrow.up.right" : "phone.arrow.down.left") }
        calls.emptyViewTitleVariants = ["Noch keine Favoriten oder Anrufe"]
        calls.updateSections([("Verpasst", missed), ("Favoriten", favorites), ("Nächste Einsätze", customers), ("Zuletzt", recent)].filter { !$0.1.isEmpty }.map { CPListSection(items: $0.1, header: $0.0, sectionIndexTitle: nil) })
    }

    /// Mit eigener Nebenstelle wählt die App selbst, sonst das iPhone.
    private func call(_ number: String, _ name: String) {
        if Phone.on, !Open.emergency(number) { Phone.shared.dial(number, name: name) } else { open("tel:" + number.filter { "+0123456789".contains($0) }) }
    }

    private func show(_ a: JSON?, message: String) {
        shown = a
        guard let a else {
            visit.title = "Nächster Einsatz"
            visit.items = [CPInformationItem(title: nil, detail: message)]
            visit.actions = []
            showChargers([], empty: "Kein anstehender Einsatz")
            chargersFor = 0
            return
        }
        let start = a.time("start")
        var items = [CPInformationItem(title: "Kund:in", detail: a.str("customer_name").isEmpty ? a.str("subject") : a.str("customer_name"))]
        if let checkin = a.time("checkin_at") {
            items.append(CPInformationItem(title: "Eingecheckt", detail: "seit \(Fmt.time(checkin)) Uhr"))
        } else if let start {
            items.append(CPInformationItem(title: "Beginn", detail: "\(Fmt.day(start)), \(Fmt.time(start)) Uhr"))
        }
        if let eta = a.time("delay_eta"), a.str("checkin_at").isEmpty {
            items.append(CPInformationItem(title: "Verspätung gemeldet", detail: "Ankunft ca. \(Fmt.time(eta)) Uhr"))
        }
        if !a.str("location").isEmpty { items.append(CPInformationItem(title: "Ort", detail: a.str("location"))) }
        if !a.str("customer_name").isEmpty && !a.str("subject").isEmpty { items.append(CPInformationItem(title: "Betreff", detail: a.str("subject"))) }
        visit.title = a.running ? "Laufender Einsatz" : "Nächster Einsatz"
        visit.items = items

        // Höchstens drei Knöpfe
        var actions: [CPTextButton] = []
        let phone = a.str("customer_phone").filter { "+0123456789".contains($0) }
        if !phone.isEmpty { actions.append(button("Anrufen") { $0.call(phone, a.str("customer_name")) }) }
        if a.str("kind") == "onsite" && !a.str("location").isEmpty && a.str("checkin_at").isEmpty {
            actions.append(button("Navigieren", style: .confirm) { $0.navigate(a) })
        }
        let write = Repo.shared.session?.writes("termine") == true && a.str("status") == "confirmed"
        if write && a.str("checkin_at").isEmpty, let start, Time.calendar.isDateInToday(start) {
            actions.append(button("Ich verspäte mich") { $0.late(a) })
        }
        visit.actions = actions
    }

    private func button(_ title: String, style: CPTextButtonStyle = .normal, _ run: @escaping @MainActor (CarDisplay) -> Void) -> CPTextButton {
        CPTextButton(title: title, textStyle: style) { [weak self] _ in
            Task { @MainActor in if let self { run(self) } }
        }
    }

    // MARK: Aktionen

    private func open(_ link: String) {
        guard let url = URL(string: link) else { return }
        scene?.open(url, options: nil) { [weak self] ok in
            if !ok { Task { @MainActor in self?.alert("Kann im Fahrzeug nicht geöffnet werden.") } }
        }
    }

    /// Navigation übernimmt Apple Karten; mit Koordinaten aus cs.ERP, sonst mit der Anschrift.
    private func navigate(_ a: JSON) {
        if let lat = a.dbl("lat"), let lng = a.dbl("lng") {
            open("maps://?daddr=\(lat),\(lng)&q=" + encoded(a.str("customer_name").isEmpty ? a.str("location") : a.str("customer_name")))
        } else {
            open("maps://?daddr=" + encoded(a.str("location")))
        }
    }

    private func encoded(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }

    /// Wie in der App: Minuten wählen, der Kunde bekommt eine Push-Nachricht mit der neuen Ankunftszeit.
    private func late(_ a: JSON) {
        let id = a.int("id")
        let start = a.time("start")
        let items = [10, 15, 20, 30, 45, 60].map { m in
            let item = CPListItem(text: Fmt.minutes(m), detailText: start.map { "Ankunft ca. \(Fmt.time($0.addingTimeInterval(Double(m) * 60))) Uhr" })
            item.handler = { [weak self] _, done in
                Task { @MainActor in
                    await self?.sendLate(id, title: a.title, minutes: m)
                    done()
                }
            }
            return item
        }
        let list = CPListTemplate(title: "Ich verspäte mich", sections: [CPListSection(items: items)])
        ui?.pushTemplate(list, animated: true, completion: nil)
    }

    private func sendLate(_ id: Int, title: String, minutes: Int) async {
        let sent = await Repo.shared.send("POST", "/api/v1/termine/\(id)/verspaetung", body: json(("minutes", .number(Double(minutes)))), title: "Verspätung: \(title)")
        ui?.popToRootTemplate(animated: true, completion: nil)
        switch sent {
        case .done(let d):
            alert(d?.bool("customer_notified") ?? true ? "Kund:in benachrichtigt." : "Gespeichert – auf Kundenseite ist keine App eingerichtet. Bitte anrufen.")
        case .queued: alert("Ohne Netz gespeichert – wird gesendet, sobald wieder Verbindung besteht.")
        case .rejected(let m, _): alert(m)
        }
        Task { _ = try? await Repo.shared.fetch(Self.path); await refresh() }
    }

    private func alert(_ text: String) {
        guard let ui else { return }
        let ok = CPAlertAction(title: "OK", style: .default) { [weak ui] _ in ui?.dismissTemplate(animated: true, completion: nil) }
        let show = { ui.presentTemplate(CPAlertTemplate(titleVariants: [text], actions: [ok]), animated: true, completion: nil) }
        if ui.presentedTemplate != nil { ui.dismissTemplate(animated: false) { _, _ in show() } } else { show() }
    }

    // MARK: Ladesäulen

    /// Alle fünf Minuten neu fragen (freie Ladepunkte ändern sich), bei einem anderen Termin sofort.
    private func loadChargers(_ a: JSON?) async {
        guard let a, a.str("kind") == "onsite" else {
            showChargers([], empty: "Kein Einsatz vor Ort")
            chargersFor = 0
            return
        }
        let id = a.int("id")
        guard id != chargersFor || chargersAt < Date().addingTimeInterval(-290) else { return }
        chargersFor = id
        chargersAt = Date()
        let data: JSON? = try? await withTimeout(15) { try await Repo.shared.direct("GET", "/api/v1/termine/\(id)/ladesaeule").obj("data") }
        guard shown?.int("id") == id else { return }
        guard let hint = data?.obj("hint") else {
            if data == nil {
                chargersFor = 0                                               // beim nächsten Mal erneut versuchen
                showChargers([], empty: "Ladesäulen nicht erreichbar")
            } else {
                showChargers([], empty: "Kein Dienstwagen verknüpft")
            }
            return
        }
        // Freie zuerst, dann nach Entfernung
        let stations = hint.list("stationen").filter { $0.dbl("lat") != nil && $0.dbl("lon") != nil }.sorted {
            let f0 = $0.int("frei", -1) != 0, f1 = $1.int("frei", -1) != 0
            return f0 != f1 ? f0 : $0.int("entfernung_m") < $1.int("entfernung_m")
        }
        let soc = hint.dbl("soc").map { "Akku \(Int($0)) %" }
        showChargers(stations, empty: "Keine freie Ladesäule in der Nähe", header: soc)
    }

    private var reloading = false

    /// Manuell (Knopf oben links): Einsatz und Ladesäulen ohne Wartezeit neu laden; doppeltes Tippen wird ignoriert.
    func reloadChargers() async {
        guard ui != nil, !reloading else { return }
        reloading = true
        defer { reloading = false }
        chargersFor = 0
        chargers.emptyViewTitleVariants = ["Wird aktualisiert …"]
        await refresh()
    }

    private func showChargers(_ stations: [JSON], empty: String, header: String? = nil) {
        let limit = min(CPListTemplate.maximumItemCount, 12)
        let items = stations.prefix(limit).map { st -> CPListItem in
            let item = CPListItem(text: Self.name(st), detailText: Self.summary(st), image: UIImage(systemName: "bolt.fill"),
                                  accessoryImage: nil, accessoryType: .disclosureIndicator)
            item.handler = { [weak self] _, done in
                Task { @MainActor in
                    self?.openCharger(st)
                    done()
                }
            }
            return item
        }
        let stand = "Stand \(Fmt.time(Date())) Uhr"
        chargers.updateSections(items.isEmpty ? [] : [CPListSection(items: items, header: [header, stand].compactMap { $0 }.joined(separator: " · "), sectionIndexTitle: nil)])
        chargers.emptyViewTitleVariants = [empty]
        chargers.emptyViewSubtitleVariants = [stand]
        // Geöffnete Ladesäule mit aktualisieren (oder als „nicht mehr frei“ kennzeichnen)
        if let d = detail, ui?.templates.contains(where: { $0 === d.template }) != true { detail = nil }
        if let d = detail {
            if let st = stations.first(where: { Self.key($0) == d.key }) {
                fill(d.template, st)
            } else if d.template.items.first?.title != "Nicht mehr in der Liste" {
                d.template.items = [CPInformationItem(title: "Nicht mehr in der Liste", detail: "Keine freien Ladepunkte mehr gemeldet. \(stand)")] + d.template.items
            }
        }
    }

    private func openCharger(_ st: JSON) {
        let t = CPInformationTemplate(title: Self.name(st), layout: .twoColumn, items: [], actions: [])
        fill(t, st)
        let lat = st.dbl("lat") ?? 0, lon = st.dbl("lon") ?? 0
        let label = "Ladesäule " + st.str("adresse")
        t.actions = [CPTextButton(title: "Navigieren", textStyle: .confirm) { [weak self] _ in
            Task { @MainActor in self?.open("maps://?daddr=\(lat),\(lon)&q=" + (self?.encoded(label) ?? "")) }
        }]
        detail = (t, Self.key(st))
        ui?.pushTemplate(t, animated: true, completion: nil)
    }

    private func fill(_ t: CPInformationTemplate, _ st: JSON) {
        var items: [CPInformationItem] = []
        let free = st.int("frei", -1), total = st.int("punkte", -1)
        if free >= 0 || total > 0 {
            let text = free < 0 ? "\(total) Ladepunkte, Belegung unbekannt"
                : total > 0 ? "\(free) von \(total) Ladepunkten" : "\(free) Ladepunkte"
            items.append(CPInformationItem(title: "Frei", detail: text))
        }
        items.append(CPInformationItem(title: "Entfernung", detail: "\(st.int("entfernung_m")) m vom Einsatzort"))
        if !st.str("adresse").isEmpty { items.append(CPInformationItem(title: "Adresse", detail: st.str("adresse"))) }
        // Eine Zeile je Stecker (die Vorlage zeigt höchstens zehn Zeilen)
        for (i, plug) in Self.plugs(st).prefix(4).enumerated() { items.append(CPInformationItem(title: i == 0 ? "Stecker" : "", detail: plug)) }
        var power: [String] = []
        if let kw = st.dbl("max_kw"), kw > 0 { power.append("bis \(Self.kw(kw))") }
        if let kw = st.dbl("auto_kw"), kw > 0 { power.append("Dienstwagen lädt mit bis \(Self.kw(kw))") }
        if !power.isEmpty { items.append(CPInformationItem(title: "Leistung", detail: power.joined(separator: ", "))) }
        items.append(CPInformationItem(title: "Stand", detail: "\(Fmt.time(Date())) Uhr, alle 5 Min. neu"))
        t.items = items
    }

    // MARK: Ladesäulen: Texte

    private static func key(_ st: JSON) -> String { String(format: "%.5f,%.5f", st.dbl("lat") ?? 0, st.dbl("lon") ?? 0) }

    private static func name(_ st: JSON) -> String { st.str("betreiber").isEmpty ? "Ladesäule" : st.str("betreiber") }

    /// „2 von 4 frei · 169 m · bis 22 kW“ (Freies zuerst: wird die Zeile gekürzt, bleibt es sichtbar)
    private static func summary(_ st: JSON) -> String {
        let free = st.int("frei", -1), total = st.int("punkte", -1)
        let state = free < 0 ? (total > 0 ? "\(total) Ladepunkte" : "") : total > 0 ? "\(free) von \(total) frei" : "\(free) frei"
        let power = st.dbl("max_kw").flatMap { $0 > 0 ? "bis " + kw($0) : nil } ?? ""
        return [state, "\(st.int("entfernung_m")) m", power, st.str("adresse")].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func kw(_ v: Double) -> String { v == v.rounded() ? "\(Int(v)) kW" : String(format: "%.1f kW", v).replacingOccurrences(of: ".", with: ",") }

    /// Stecker als „2× Typ 2 · 22 kW“; ältere Server liefern nur die Steckerarten („typ2“, „ccs“).
    private static func plugs(_ st: JSON) -> [String] {
        guard case .array(let list) = st["stecker"] else { return [] }
        return list.compactMap { p in
            if case .object = p {
                let typ = p.str("typ").isEmpty ? plugName(p.str("schluessel")) : p.str("typ")
                guard !typ.isEmpty else { return nil }
                let count = p.int("anzahl", 0)
                return [(count > 0 ? "\(count)× " : "") + typ, p.dbl("kw").flatMap { $0 > 0 ? kw($0) : nil }].compactMap { $0 }.joined(separator: " · ")
            }
            let name = plugName(p.stringValue)
            return name.isEmpty ? nil : name
        }
    }

    private static func plugName(_ key: String) -> String {
        switch key.lowercased() {
        case "": return ""
        case "ccs": return "CCS"
        case "typ2", "type2": return "Typ 2"
        case "chademo": return "CHAdeMO"
        case "schuko": return "Schuko"
        case "tesla": return "Tesla"
        default: return key
        }
    }
}
