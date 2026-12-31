import SwiftUI
@preconcurrency import UserNotifications
import CsKit

/// Was cs.ERP (Kund:innen) vom gemeinsamen Teil unterscheidet. Gegenstück: Team/App/Product.swift, gleiche Namen.
/// Diese App fragt nie nach dem Standort und enthält keine Funktionen für Mitarbeiter:innen.
@MainActor
enum Product {
    /// Kontoart, die diese App annimmt
    static let customer = true
    static let wrongAccount = "cs.ERP ist für Kund:innen. Für Mitarbeiter:innen gibt es die App cs.ERP MA."
    static let pairHint = "Im Kundenportal unter Meine Daten → „App verbinden“."
    static let pushHint = "Welche Ereignisse gemeldet werden, legen Sie im Kundenportal unter Meine Daten fest."
    static let search: Screen? = nil

    static func tabs(_ s: Session) -> [AppTab] {
        [
            AppTab(key: "start", label: "Übersicht", icon: "house", content: AnyView(CustomerHome()), split: false),
            AppTab(key: "termine", label: "Termine", icon: "calendar", content: AnyView(PortalAppointments()), split: false),
            AppTab(key: "tickets", label: "Anfragen", icon: "ticket", content: AnyView(PortalTickets())),
            AppTab(key: "it", label: "Meine IT", icon: "desktopcomputer", content: AnyView(PortalIt()), split: false),
            AppTab(key: "mehr", label: "Mehr", icon: "ellipsis", content: AnyView(CustomerMore())),
        ]
    }

    static func newItem() {}

    // MARK: Hintergrund (aufgerufen von Background)

    static func launch() {}
    static func resumed() {}
    static func connected() {}
    static func disconnecting() {}
    static func stop() {}
    static func load(_ s: Session) async { _ = try? await Repo.shared.fetch(watchPath) }
    static func synced() {}
    static func replanned() {}
    static func wake(_ reason: String) async -> Bool { false }
    static let categories: Set<UNNotificationCategory> = []

    // MARK: Uhr

    static let watchPath = "/api/v1/portal/termine"

    static func watchSnapshot(_ s: Session, pending: Int) -> WatchSnapshot {
        let rows = Repo.shared.cached(watchPath)?.0.list("data") ?? []
        return .customer(name: s.name, rows: rows, pending: pending, offline: !Repo.shared.online)
    }

    static func watchAction(_ r: WatchRequest, _ s: Session) async -> WatchReply { WatchReply(ok: false, text: "Keine Berechtigung.") }

    // MARK: Knöpfe in Mitteilungen

    static func handle(action: String, id: Int, url: String, notes: String, leftAt: Date?) async -> Bool { false }
}

/// Alle Ansichten, die über einem Reiter liegen können.
enum Screen: Hashable, Codable {
    case portalTicket(Int)
    case portalTicketNew
    case portalLive(Int)
    case portalRequest
    case portalDocuments
    case queue
    case settings

    var startsColumn: Bool { false }
}

/// Eine eigene Identität je Bildschirm: sonst behielte am iPad die Detailspalte beim Wechsel die Daten des vorherigen Eintrags.
struct ScreenContent: View {
    let screen: Screen
    var body: some View { content.id(screen) }

    @ViewBuilder private var content: some View {
        switch screen {
        case .portalTicket(let id): PortalTicketScreen(id: id)
        case .portalTicketNew: PortalTicketForm()
        case .portalLive(let id): PortalLiveScreen(id: id)
        case .portalRequest: PortalRequestForm()
        case .portalDocuments: PortalDocumentsScreen()
        case .queue: QueueScreen()
        case .settings: SettingsScreen()
        }
    }
}

extension Nav {
    /// Ziel einer Benachrichtigung (Adressen wie im Kundenportal).
    func open(_ url: String) {
        let link = Address(url)
        let target: (String, Screen?)
        switch link.area {
        case "termine": target = ("termine", link.live.map { .portalLive($0) })
        case "tickets", "anfragen": target = ("tickets", link.id.map { .portalTicket($0) })
        case "belege": target = ("mehr", .portalDocuments)
        case "profil", "update": target = ("mehr", .settings)
        case "warteschlange": target = ("mehr", .queue)
        default: return
        }
        select(target.0)
        if let s = target.1 { go(s) }
    }
}

extension View {
    func productActivities() -> some View { self }
}

/// Keine zusätzlichen Einstellungen für Kund:innen
struct ProfileSettings: View {
    let s: Session
    var body: some View { EmptyView() }
}

struct VisitSettings: View {
    let s: Session
    var body: some View { EmptyView() }
}
