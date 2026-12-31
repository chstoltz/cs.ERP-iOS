import SwiftUI
import CoreSpotlight
@preconcurrency import UserNotifications
import CsKit

/// Was cs.ERP MA (Mitarbeiter:innen) vom gemeinsamen Teil unterscheidet. Gegenstück: Kunden/App/Product.swift, gleiche Namen.
@MainActor
enum Product {
    /// Kontoart, die diese App annimmt
    static let customer = false
    static let wrongAccount = "cs.ERP MA ist für Mitarbeiter:innen. Für Ihr Kundenkonto gibt es die App cs.ERP."
    static let pairHint = "In cs.ERP unter Mein Profil → „App verbinden“."
    static let pushHint = "Welche Ereignisse gemeldet werden, legen Sie in cs.ERP unter Mein Profil fest."
    static let search: Screen? = Screen.search

    static func tabs(_ s: Session) -> [AppTab] {
        var t: [AppTab] = []
        if s.reads("termine") {
            t.append(AppTab(key: "einsatz", label: "Einsatz", icon: "location", content: AnyView(StaffToday())))
            t.append(AppTab(key: "termine", label: "Termine", icon: "calendar", content: AnyView(StaffAppointments())))
        }
        if s.reads("tickets") { t.append(AppTab(key: "tickets", label: "Tickets", icon: "ticket", content: AnyView(StaffTickets()))) }
        if s.reads("kunden") { t.append(AppTab(key: "kunden", label: "Kund:innen", icon: "person.2", content: AnyView(StaffCustomers()))) }
        t.append(AppTab(key: "mehr", label: "Mehr", icon: "ellipsis", content: AnyView(StaffMore())))
        return t
    }

    /// ⌘N je Reiter
    static func newItem() {
        guard let s = Repo.shared.session else { return }
        switch Nav.shared.tab {
        case "tickets" where s.writes("tickets"): Nav.shared.go(.ticketNew(nil))
        case "termine", "einsatz": if s.writes("termine") { Nav.shared.go(.appointmentEdit(nil)) }
        default: break
        }
    }

    // MARK: Hintergrund (aufgerufen von Background)

    static func launch() { Assist.launch(); Phone.shared.launch() }

    /// Start der App mit Zugang. Von iOS wegen eines Ortsereignisses gestartet: der Standortdienst muss sofort wieder bereitstehen
    static func resumed() { GeoWatcher.shared.replan() }

    static func connected() { Files.register() }

    static func disconnecting() {
        Files.unregister()
        LiveVisit.endAll()
        Spotlight.clear()
    }

    static func stop() {
        GeoWatcher.shared.stopAll()
        Location.shared.stop()
        Phone.shared.forget()
    }

    static func load(_ s: Session) async {
        let repo = Repo.shared
        if s.reads("termine") {
            _ = try? await repo.fetch("/api/v1/einsatz")
            _ = try? await repo.fetch(Repo.upcomingPath())
        }
        if s.vehicle { _ = try? await repo.fetch("/api/v1/app/fahrzeug") }       // auch für die Uhr
    }

    static func synced() { Spotlight.index() }

    static func replanned() {
        GeoWatcher.shared.replan()
        LiveVisit.update()
    }

    /// Stille Nachricht von cs.ERP: Beginn der Live-Anfahrt – Einsätze laden und die Ortsprüfung starten.
    static func wake(_ reason: String) async -> Bool {
        guard reason == "tracking" else { return false }
        _ = try? await Repo.shared.fetch("/api/v1/einsatz")
        GeoWatcher.shared.replan()
        return true
    }

    static var categories: Set<UNNotificationCategory> { Notifier.visitCategories }

    // MARK: Uhr

    static func watchSnapshot(_ s: Session, pending: Int) -> WatchSnapshot {
        let repo = Repo.shared
        let rows = repo.cached(watchPath)?.0.list("data") ?? []
        let vehicle = s.vehicle ? repo.cached("/api/v1/app/fahrzeug")?.0.obj("data") : nil
        return .staff(name: s.name, write: s.writes("termine"), rows: rows.map(repo.overlay), pending: pending, offline: !repo.online, vehicle: vehicle)
    }

    static let watchPath = "/api/v1/einsatz"

    /// Ein-/Auschecken und Verspätung, die die Uhr ohne eigenes Netz hierher schickt.
    static func watchAction(_ r: WatchRequest, _ s: Session) async -> WatchReply {
        let repo = Repo.shared
        guard s.writes("termine") else { return WatchReply(ok: false, text: "Keine Berechtigung.") }
        guard let a = WatchLink.snapshot().item(r.id) else { return WatchReply(ok: false, text: "Termin nicht gefunden.") }
        let at = Date()
        switch r.action {
        case .checkIn where Assignments.canCheckIn(a):
            let p = await Location.current()
            return .from(await repo.checkIn(r.id, title: a.title, at: at, lat: p?.coordinate.latitude, lng: p?.coordinate.longitude,
                                            accuracy: p?.horizontalAccuracy, auto: false), done: "Eingecheckt um \(Fmt.time(at)).")
        case .checkOut where Assignments.canCheckOut(a):
            let p = await Location.current()
            return .from(await repo.checkOut(r.id, title: a.title, at: at, notes: r.notes.trimmingCharacters(in: .whitespacesAndNewlines),
                                             lat: p?.coordinate.latitude, lng: p?.coordinate.longitude), done: "Ausgecheckt um \(Fmt.time(at)).")
        case .undo where Assignments.canUndo(a):
            return .from(await repo.undoCheckIn(r.id), done: "Einchecken zurückgenommen.")
        case .late where a.str("checkin_at").isEmpty && r.minutes > 0:
            return .from(await repo.send("POST", "/api/v1/termine/\(r.id)/verspaetung", body: json(("minutes", .number(Double(r.minutes)))), title: "Verspätung: \(a.title)"),
                         done: "Kundenseite benachrichtigt: \(r.minutes) Minuten später.")
        default:
            return WatchReply(ok: false, text: "Das geht bei diesem Termin gerade nicht.")
        }
    }

    // MARK: Knöpfe in Mitteilungen

    /// true = erledigt; sonst öffnet die App die Adresse der Mitteilung.
    static func handle(action: String, id: Int, url: String, notes: String, leftAt: Date?) async -> Bool {
        let repo = Repo.shared
        if action == Notifier.undo && id > 0 {
            // Automatisches Einchecken direkt aus der Mitteilung zurücknehmen
            let r = await repo.undoCheckIn(id)
            if case .rejected(let m, _) = r { Notifier.show("einsatz-\(id)", title: "Nicht zurückgenommen", body: m, url: "/termine/\(id)") }
            Background.replan()
            return true
        }
        if action == Notifier.checkOutNote && id > 0 {
            let a = repo.cached("/api/v1/einsatz")?.0.list("data").first { $0.int("id") == id }.map(repo.overlay)
            guard let a, Assignments.canCheckOut(a) else { return true }
            let p = await Location.current()
            let at = leftAt ?? Date()
            let r = await repo.checkOut(id, title: a.title, at: at, notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
                                        lat: p?.coordinate.latitude, lng: p?.coordinate.longitude)
            switch r {
            case .rejected(let m, _): Notifier.show("einsatz-\(id)", title: "Nicht ausgecheckt", body: m, url: "/termine/\(id)?auschecken")
            case .queued: Notifier.show("einsatz-\(id)", title: "Ausgecheckt um \(Fmt.time(at))", body: a.title + "\nWird übertragen, sobald wieder Netz da ist.")
            case .done: Notifier.show("einsatz-\(id)", title: "Ausgecheckt um \(Fmt.time(at))", body: a.title)
            }
            return true
        }
        if [Notifier.checkIn, Notifier.route, Notifier.late15].contains(action) && id > 0 {
            let a = (repo.cached("/api/v1/einsatz")?.0.list("data") ?? []).first { $0.int("id") == id }.map(repo.overlay)
            switch action {
            case Notifier.route:
                if let place = a?.str("location"), !place.isEmpty { Open.navigate(place) } else { Nav.shared.open(url) }
            case Notifier.checkIn:
                guard let a, Assignments.canCheckIn(a) else {
                    Notifier.show("einsatz-\(id)", title: "Nicht eingecheckt", body: "Der Termin lässt sich gerade nicht einchecken.", url: url)
                    return true
                }
                let p = await Location.current()
                let at = Date()
                let r = await repo.checkIn(id, title: a.title, at: at, lat: p?.coordinate.latitude, lng: p?.coordinate.longitude, accuracy: p?.horizontalAccuracy, auto: false)
                if case .rejected(let m, _) = r { Notifier.show("einsatz-\(id)", title: "Nicht eingecheckt", body: m, url: url) }
                else { LiveVisit.update(); Background.replan() }
            default:
                let r = await repo.send("POST", "/api/v1/termine/\(id)/verspaetung", body: json(("minutes", .number(15))), title: "Verspätung: \(a?.title ?? "Termin")")
                if case .rejected(let m, _) = r { Notifier.show("verspaetung-\(id)", title: "Verspätung nicht gemeldet", body: m, url: url) }
            }
            return true
        }
        return false
    }
}

/// Alle Ansichten, die über einem Reiter liegen können (wie `Screen` in cs.ERP (Android)).
enum Screen: Hashable, Codable {
    case appointment(Int, checkout: Bool = false)
    case appointmentEdit(Int?, customer: Pick? = nil)
    case ticket(Int)
    case ticketNew(Pick?)
    case customer(Int)
    case sheet(String, Int)
    case sheetNew(String, label: String, customer: Pick? = nil)
    case itArea(String, label: String, customer: Pick? = nil)
    case articles
    case documents(Pick?)
    case document(Int)
    case documentNew(Pick?)
    case customerTickets(Pick)
    case customerAppointments(Pick)
    case queue
    case settings
    case search
    case vehicle
    case week
    case sketch(ticket: Int)
    /// Telefon: Wählfeld, Favoriten, Anrufe, Nicht stören
    case phone(String = "")
    /// Seite, die der Server beschreibt (Einkauf, Tools)
    case server(String)

    /// Kund:in: beginnt in der dreispaltigen Ansicht am iPad die mittlere Spalte neu
    var startsColumn: Bool { if case .customer = self { return true }; return false }
}

/// Ausgewählte Kund:in
struct Pick: Hashable, Codable {
    let id: Int
    let name: String
}

/// Eine eigene Identität je Bildschirm: sonst behielte am iPad die Detailspalte beim Wechsel zu einem anderen Termin den Zustand
/// (und damit die Daten) des vorherigen – erst „Zurück“ hätte den neuen gezeigt.
struct ScreenContent: View {
    let screen: Screen
    var body: some View { content.id(screen) }

    @ViewBuilder private var content: some View {
        switch screen {
        case .appointment(let id, let checkout): AppointmentScreen(id: id, checkout: checkout)
        case .appointmentEdit(let id, let customer): AppointmentForm(id: id, preset: customer)
        case .ticket(let id): TicketScreen(id: id)
        case .ticketNew(let customer): TicketForm(preset: customer)
        case .customer(let id): CustomerScreen(id: id)
        case .sheet(let art, let id): SheetScreen(art: art, id: id)
        case .sheetNew(let art, let label, let customer): SheetForm(art: art, label: label, customer: customer)
        case .itArea(let key, let label, let customer): ItAreaScreen(key: key, label: label, customer: customer)
        case .articles: ArticlesScreen()
        case .documents(let customer): DocumentsScreen(customer: customer)
        case .document(let id): DocumentScreen(id: id)
        case .documentNew(let customer): DocumentForm(preset: customer)
        case .customerTickets(let customer): CustomerTicketsScreen(customer: customer)
        case .customerAppointments(let customer): CustomerAppointmentsScreen(customer: customer)
        case .queue: QueueScreen()
        case .settings: SettingsScreen()
        case .search: SearchScreen()
        case .vehicle: VehicleScreen()
        case .week: WeekScreen()
        case .sketch(let ticket): SketchScreen(ticket: ticket)
        case .phone(let tab): PhoneBookScreen(tab: tab)
        case .server(let ref): ServerPageScreen(ref: ref)
        }
    }
}

extension Nav {
    /// Ziel einer Benachrichtigung (Adressen wie in cs.ERP).
    func open(_ url: String) {
        let link = Address(url)
        let id = link.id
        let target: (String, Screen?)
        switch link.area {
        case "termine":
            if let id { target = ("einsatz", .appointment(id, checkout: link.query == "auschecken")) } else { target = ("termine", nil) }
        case "einsatz": target = ("einsatz", nil)
        case "tickets", "anfragen": target = ("tickets", id.map { .ticket($0) })
        case "kunden": target = ("kunden", id.map { .customer($0) })
        case "belege": target = ("mehr", id.map { .document($0) } ?? .documents(nil))
        case "einkauf", "tools": target = ("mehr", .server(url))
        case "it" where url.hasPrefix("/it/scans/"): target = ("mehr", .server(url))
        case "telefon" where url.hasPrefix("/telefon/aufnahmen"): target = ("mehr", .server(url))
        case "telefon", "anrufe": target = ("mehr", .phone("anrufe"))
        case "profil", "update": target = ("mehr", .settings)
        case "warteschlange": target = ("mehr", .queue)
        default: return
        }
        select(target.0)
        if let s = target.1 { go(s) }
    }
}

extension View {
    /// Spotlight: Kund:innen und Tickets; Handoff eines Termins
    func productActivities() -> some View {
        onContinueUserActivity(CSSearchableItemActionType) { act in
            guard let id = act.userInfo?[CSSearchableItemActivityIdentifier] as? String, Repo.shared.session != nil else { return }
            Nav.shared.open(id)
        }
        .onContinueUserActivity(AppIds.bundle + ".termin") { act in
            guard let url = act.userInfo?["url"] as? String, Repo.shared.session != nil else { return }
            Nav.shared.open(url)
        }
        .callsFromIOS()
        .modifier(PhoneLayer())
    }
}

/// Menüleiste bei angeschlossener Tastatur (⌘ gedrückt halten zeigt die Kürzel).
struct CsErpCommands: Commands {
    var body: some Commands {
        CommandMenu("Einsatz") {
            Button("Nächster Einsatz") { Nav.shared.select("einsatz") }.keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Warteschlange") { Nav.shared.select("mehr"); Nav.shared.go(.queue) }
        }
    }
}
