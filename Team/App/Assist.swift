import SwiftUI
import AppIntents
import ActivityKit
import CoreSpotlight
import TipKit
import FileProvider
import CsKit

// MARK: Live-Aktivität

/// Live-Aktivität für den eigenen nächsten bzw. laufenden Einsatz (Sperrbildschirm, Dynamic Island, Smart Stack der Uhr).
@MainActor
enum LiveVisit {
    /// Ab so vielen Minuten vor Beginn erscheint die Aktivität
    static let lead: TimeInterval = 90 * 60

    private static func target() -> JSON? {
        let repo = Repo.shared
        guard let s = repo.session, s.writes("termine") else { return nil }
        let rows = (repo.cached("/api/v1/einsatz")?.0.list("data") ?? []).map(repo.overlay).filter { $0.int("assigned_to") == s.userId }
        if let running = rows.first(where: \.running) { return running }
        let now = Date()
        return rows.filter { $0.str("status") == "confirmed" && $0.str("checkin_at").isEmpty }
            .compactMap { a in a.time("start").map { (a, $0) } }
            .filter { $0.1 > now.addingTimeInterval(-30 * 60) && $0.1 < now.addingTimeInterval(lead) }
            .min { $0.1 < $1.1 }?.0
    }

    /// Nach jedem Abgleich und jeder Änderung: starten, aktualisieren oder beenden.
    static func update() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let a = target()
        let current = Activity<VisitAttributes>.activities
        Task {
            for act in current where act.attributes.id != a?.int("id") { await act.end(nil, dismissalPolicy: .immediate) }
            guard let a else { return }
            let state = VisitAttributes.ContentState(phase: a.running ? "laeuft" : "vorher", start: a.time("start"), checkin: a.time("checkin_at"),
                                                     eta: a.time("delay_eta"), depart: a.time("depart_at"))
            let stale = a.running ? nil : (a.time("end") ?? a.time("start")?.addingTimeInterval(3600))
            if let act = current.first(where: { $0.attributes.id == a.int("id") }) {
                await act.update(ActivityContent(state: state, staleDate: stale))
            } else {
                let attrs = VisitAttributes(id: a.int("id"), customer: a.str("customer_name"), subject: a.str("subject"), place: a.str("location"))
                _ = try? Activity.request(attributes: attrs, content: ActivityContent(state: state, staleDate: stale))
            }
        }
    }

    static func endAll() {
        Task { for act in Activity<VisitAttributes>.activities { await act.end(nil, dismissalPolicy: .immediate) } }
    }
}

// MARK: Kurzbefehle und Siri

@MainActor
enum Assist {
    /// Beim Start: Absichten mit der App verbinden, Tipps einrichten, Dateien-Ort anmelden.
    static func launch() {
        IntentRunner.handler = { action in await Assist.run(action) }
        try? Tips.configure([.displayFrequency(.daily)])
        Files.register()
    }

    private static func own() -> [JSON] {
        let repo = Repo.shared
        guard let s = repo.session else { return [] }
        return (repo.cached("/api/v1/einsatz")?.0.list("data") ?? []).map(repo.overlay).filter { $0.int("assigned_to") == s.userId }
    }

    private static func next() -> JSON? {
        own().filter { $0.str("status") == "confirmed" && $0.str("checkout_at").isEmpty }
            .min { ($0.running ? Date.distantPast : $0.time("start") ?? .distantFuture) < ($1.running ? Date.distantPast : $1.time("start") ?? .distantFuture) }
    }

    static func run(_ action: IntentRunner.Action) async -> String {
        let repo = Repo.shared
        guard let s = repo.session else { return "cs.ERP MA ist noch nicht verbunden." }
        _ = try? await repo.fetch("/api/v1/einsatz")
        guard let a = next() else { return "Heute und morgen keine eigenen Einsätze." }
        switch action {
        case .next:
            if a.running { return "Sie sind seit \(Fmt.time(a.time("checkin_at"))) Uhr bei \(a.title)." }
            let when = a.time("start").map { (Time.calendar.isDateInToday($0) ? "Heute" : Fmt.day($0)) + " um " + Fmt.time($0) + " Uhr" } ?? "Ohne Uhrzeit"
            return "\(when): \(a.title)" + (a.str("location").isEmpty ? "." : ", \(a.str("location")).") + (a.departText.isEmpty ? "" : " \(a.departText).")
        case .checkIn:
            guard s.writes("termine"), Assignments.canCheckIn(a) else { return a.running ? "Sie sind bereits eingecheckt." : "Bei \(a.title) lässt sich heute noch nicht einchecken." }
            let p = await Location.current()
            let at = Date()
            let r = await repo.checkIn(a.int("id"), title: a.title, at: at, lat: p?.coordinate.latitude, lng: p?.coordinate.longitude, accuracy: p?.horizontalAccuracy, auto: false)
            LiveVisit.update()
            switch r {
            case .rejected(let m, _): return m
            case .queued: return "Eingecheckt um \(Fmt.time(at)) – wird übertragen, sobald wieder Netz da ist."
            case .done: return "Eingecheckt um \(Fmt.time(at)) bei \(a.title)."
            }
        case .late(let minutes):
            guard s.writes("termine"), a.str("checkin_at").isEmpty else { return "Für \(a.title) lässt sich keine Verspätung melden." }
            let r = await repo.send("POST", "/api/v1/termine/\(a.int("id"))/verspaetung", body: json(("minutes", .number(Double(minutes)))), title: "Verspätung: \(a.title)")
            LiveVisit.update()
            switch r {
            case .rejected(let m, _): return m
            case .queued: return "Verspätung vorgemerkt – wird gesendet, sobald wieder Netz da ist."
            case .done(let d): return d?.bool("customer_notified") ?? true ? "Die Kundenseite weiß Bescheid: \(minutes) Minuten später." : "Gespeichert – die Kundenseite hat keine App. Bitte anrufen."
            }
        case .checkOut:
            return "Zum Auschecken bitte die App öffnen."
        }
    }
}

/// Neues Ticket: öffnet die App mit dem Formular.
struct NewTicketIntent: AppIntent {
    static let title: LocalizedStringResource = "Ticket anlegen"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        Nav.shared.select("tickets")
        Nav.shared.go(.ticketNew(nil))
        return .result()
    }
}

struct CsErpShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NextVisitIntent(), phrases: ["Nächster Einsatz in \(.applicationName)", "Wann ist mein nächster Termin in \(.applicationName)"],
                    shortTitle: "Nächster Einsatz", systemImageName: "calendar")
        AppShortcut(intent: CheckInIntent(), phrases: ["In \(.applicationName) einchecken", "Einchecken mit \(.applicationName)"],
                    shortTitle: "Einchecken", systemImageName: "play.circle")
        AppShortcut(intent: LateIntent(), phrases: ["Ich verspäte mich in \(.applicationName)", "Verspätung melden mit \(.applicationName)"],
                    shortTitle: "Ich verspäte mich", systemImageName: "hourglass")
        AppShortcut(intent: NewTicketIntent(), phrases: ["Ticket anlegen in \(.applicationName)", "Neues Ticket in \(.applicationName)"],
                    shortTitle: "Ticket anlegen", systemImageName: "ticket")
        AppShortcut(intent: CallFavoriteIntent(), phrases: ["\(\.$favorite) mit \(.applicationName) anrufen", "Mit \(.applicationName) \(\.$favorite) anrufen", "Favorit anrufen in \(.applicationName)"],
                    shortTitle: "Favorit anrufen", systemImageName: "phone")
    }
}

// MARK: Spotlight

/// Kund:innen und offene Tickets in der Spotlight-Suche – nur Name bzw. Nummer und Betreff, nichts weiter.
@MainActor
enum Spotlight {
    nonisolated static let domain = AppIds.bundle

    static func index() {
        let repo = Repo.shared
        guard let s = repo.session else { return clear() }
        var items: [CSSearchableItem] = []
        if s.reads("kunden"), let list = repo.cached("/api/v1/kunden?limit=200")?.0.list("data") {
            for c in list.prefix(500) {
                let a = CSSearchableItemAttributeSet(contentType: .contact)
                a.title = c.str("name")
                a.contentDescription = c.str("number")
                items.append(CSSearchableItem(uniqueIdentifier: "/kunden/\(c.int("id"))", domainIdentifier: domain + ".kunden", attributeSet: a))
            }
        }
        if s.reads("tickets"), let list = repo.cached("/api/v1/tickets?status=active&limit=200")?.0.list("data") {
            for t in list.prefix(500) {
                let a = CSSearchableItemAttributeSet(contentType: .text)
                a.title = t.str("number") + " " + t.str("subject")
                a.contentDescription = t.str("customer_name")
                items.append(CSSearchableItem(uniqueIdentifier: "/tickets/\(t.int("id"))", domainIdentifier: domain + ".tickets", attributeSet: a))
            }
        }
        let index = CSSearchableIndex.default()
        index.deleteSearchableItems(withDomainIdentifiers: [domain + ".kunden", domain + ".tickets"]) { _ in
            if !items.isEmpty { index.indexSearchableItems(items) }
        }
    }

    static func clear() { CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domain + ".kunden", domain + ".tickets"]) }
}

// MARK: Tipps

struct SwipeTip: Tip {
    var title: Text { Text("Wischen spart Wege") }
    var message: Text? { Text("Nach links wischen sagt einen Termin ab, nach rechts markiert ihn als erledigt. Gedrückt halten zeigt weitere Aktionen.") }
    var image: Image? { Image(systemName: "hand.draw") }
}

struct DepartTip: Tip {
    var title: Text { Text("Pünktlich losfahren") }
    var message: Text? { Text("cs.ERP meldet sich, wenn es Zeit ist loszufahren. Den Puffer stellen Sie in den Einstellungen ein.") }
    var image: Image? { Image(systemName: "car.side") }
}

// MARK: Dateien

/// Ort „cs.ERP MA“ in der Dateien-App (File-Provider-Erweiterung) und Zugang für „Teilen“ – nur für Mitarbeiter:innen.
@MainActor
enum Files {
    static let domain = NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("erpel"), displayName: "cs.ERP MA")

    static func register() {
        let repo = Repo.shared
        if repo.session != nil {
            SharedAccess.write(server: repo.store.server, token: repo.store.token)
            NSFileProviderManager.add(domain) { _ in NSFileProviderManager(for: domain)?.signalEnumerator(for: .rootContainer) { _ in } }
        } else {
            unregister()
        }
    }

    static func unregister() {
        SharedAccess.clear()
        NSFileProviderManager.remove(domain) { _ in }
    }
}
