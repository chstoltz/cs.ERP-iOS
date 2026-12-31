import WidgetKit
import Foundation
import Network
import UIKit
@preconcurrency import UserNotifications
import BackgroundTasks
import CsKit

/// Arbeit außerhalb der Ansichten: Warteschlange senden, sobald wieder Netz da ist; Abgleich beim Öffnen der App.
@MainActor
enum Background {
    private static let monitor = NWPathMonitor()
    private static var started = false

    static func launch() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in whenOnline() }
        }
        monitor.start(queue: DispatchQueue(label: "cs.erp.net"))
        Repo.shared.db.purge(olderThan: Date().addingTimeInterval(-30 * 86_400))
        UNUserNotificationCenter.current().setNotificationCategories(Product.categories)
        WatchLink.start()
        Product.launch()
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshTask, using: nil) { task in
            Task { @MainActor in
                schedule()
                let work = Task { await sync() }
                task.expirationHandler = { work.cancel() }
                await work.value
                task.setTaskCompleted(success: true)
            }
        }
        guard Repo.shared.signedIn else { return }
        // Auch ohne erlaubte Mitteilungen: stille Nachrichten (Beginn der Live-Anfahrt) kommen trotzdem an
        UIApplication.shared.registerForRemoteNotifications()
        Product.resumed()
        schedule()
    }

    static let refreshTask = AppIds.bundle + ".sync"

    /// Abgleich im Hintergrund (iOS entscheidet, wann genau)
    static func schedule() {
        let r = BGAppRefreshTaskRequest(identifier: refreshTask)
        r.earliestBeginDate = Date().addingTimeInterval(30 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    /// Nach dem Anmelden
    static func connected() {
        Product.connected()
        UIApplication.shared.registerForRemoteNotifications()
        schedule()
        Task { await sync() }
    }

    /// Vor dem Abmelden: Gerät beim Server austragen (Push)
    static func disconnecting() async {
        await Push.unregister()
        Product.disconnecting()
    }

    static func stop() {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        UIApplication.shared.unregisterForRemoteNotifications()
        BGTaskScheduler.shared.cancelAllTaskRequests()
        Product.stop()
    }

    /// Vorgemerktes senden, sobald wieder Verbindung besteht.
    static func whenOnline() {
        let repo = Repo.shared
        guard repo.signedIn, repo.outbox.contains(where: { $0.error == nil }) else { return }
        Task { await repo.flush() }
    }

    /// Beim Öffnen der App: Zugang prüfen, Warteschlange senden, Termine für Erinnerungen und Einchecken laden.
    static func sync() async {
        let repo = Repo.shared
        guard repo.signedIn else { return }
        do { try await repo.refreshSession() } catch { return }
        await repo.flush()
        guard let s = repo.session else { return }
        await Product.load(s)
        repo.touched()
        replan()
        Product.synced()
    }

    /// Erinnerungen, Geofencing und Live-Anfahrt nach den bekannten Terminen ausrichten.
    static func replan() {
        Planner.replan()
        Product.replanned()
    }
}

@MainActor
enum Notifier {
    /// Einmal nach dem Anmelden; später geht es über die iOS-Einstellungen.
    static func askOnce() async {
        guard Repo.shared.db.markShown("gefragt-benachrichtigungen") else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    static func allowed() async -> Bool {
        let s = await UNUserNotificationCenter.current().notificationSettings()
        return s.authorizationStatus == .authorized || s.authorizationStatus == .provisional
    }

    static func show(_ id: String, title: String, body: String, url: String = "", at: Date? = nil) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        if !url.isEmpty { c.userInfo = ["url": url] }
        let trigger = at.map { UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: $0), repeats: false) }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: trigger))
    }

    static func signedOut(_ message: String) {
        show("abgemeldet", title: "Abgemeldet", body: message + " Bitte erneut anmelden.")
    }
}

/// Erinnerungen als geplante Mitteilungen aus den zwischengespeicherten Terminen – funktioniert ohne Netz und ohne Push.
@MainActor
enum Planner {
    private static let prefix = "erinnerung-"

    private static func appointments(_ s: Session) -> [JSON] {
        let repo = Repo.shared
        // Der Pfad enthält das Tagesdatum: nach Mitternacht ohne Netz auf die letzten Tage zurückgreifen
        let paths = s.customer ? ["/api/v1/portal/termine"]
            : (0...6).map { Repo.upcomingPath(Time.calendar.date(byAdding: .day, value: -$0, to: Date())!) }
        let list = paths.lazy.compactMap { repo.cached($0) }.first?.0.list("data") ?? []
        return list.map { repo.overlay($0) }
    }

    /// Widget „Nächster Einsatz“: die nächsten Termine in den gemeinsamen Schlüsselbund, dann neu zeichnen lassen.
    static func widget() {
        if let s = Repo.shared.session {
            let list = NextVisit.upcoming(appointments(s), customer: s.customer, userId: s.userId)
            Keychain.writeShared(NextVisit.encode(list), service: AppIds.widgetService, account: "naechste", group: AppIds.widgetGroup)
        } else {
            Keychain.writeShared("", service: AppIds.widgetService, account: "naechste", group: AppIds.widgetGroup)
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func replan() {
        widget()
        let center = UNUserNotificationCenter.current()
        // Mit Apple Push schickt cs.ERP die Erinnerungen selbst; iOS zeigt sie ohne die App zu fragen, eigene kämen doppelt
        let serverPushes = !Repo.shared.store.pushToken.isEmpty && Repo.shared.session?.boot.obj("push")?.bool("apns") == true
        guard let s = Repo.shared.session, let r = s.boot.obj("reminders"), !serverPushes else {
            Task {
                let list = await center.pendingNotificationRequests()
                center.removePendingNotificationRequests(withIdentifiers: list.map(\.identifier).filter { $0.hasPrefix(prefix) })
            }
            return
        }
        var events: [String: Bool] = [:]
        for e in s.boot.obj("push")?.list("events") ?? [] { events[e.str("key")] = e.bool("on", true) }
        let now = Date()
        let db = Repo.shared.db
        let plan = Reminders.plan(appointments(s), customer: s.customer, userId: s.userId, minutesBefore: r.int("minutes_before"),
                                  eveTime: r.str("eve_time"), events: events)
        var future: [(Date, UNNotificationRequest)] = []
        for item in plan where !db.wasShown(item.tag) && now < item.until {
            let c = UNMutableNotificationContent()
            c.title = item.title
            c.body = item.body
            c.sound = .default
            c.userInfo = ["url": item.url]
            c.threadIdentifier = "erinnerungen"
            let at = item.at
            if at <= now {
                // Schon fällig: nur zeigen, wenn sie nie eingeplant war (sonst hat iOS sie bereits gezeigt)
                if db.markShown("geplant-" + item.tag) { center.add(UNNotificationRequest(identifier: prefix + item.tag, content: c, trigger: nil)) }
                continue
            }
            let trigger = UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: at), repeats: false)
            future.append((at, UNNotificationRequest(identifier: prefix + item.tag, content: c, trigger: trigger)))
        }
        // iOS behält höchstens 64 geplante Mitteilungen
        let chosen = future.sorted { $0.0 < $1.0 }.prefix(50)
        for (_, q) in chosen { db.markShown("geplant-" + q.identifier.dropFirst(prefix.count)) }
        let keep = Set(chosen.map { $0.1.identifier })
        let requests = chosen.map(\.1)
        Task {
            let pending = await center.pendingNotificationRequests()
            center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(prefix) && !keep.contains($0) })
            for q in requests { try? await center.add(q) }
        }
    }
}

/// Apple Push: das Gerätekennzeichen geht an cs.ERP; verschickt wird, sobald dort die Zugangsdaten von Apple eingetragen sind.
@MainActor
enum Push {
    static func registered(_ token: String) async {
        let repo = Repo.shared
        guard repo.signedIn, token != repo.store.pushToken else { return }
        do {
            _ = try await repo.direct("POST", "/api/v1/app/push/apns", body: json(("token", .string(token)), ("environment", .string(environment)), ("bundle", .string(AppIds.bundle))))
            repo.store.pushToken = token
            try? await repo.refreshSession()                                    // weiß jetzt, ob cs.ERP Apple Push verschickt
            Planner.replan()
        } catch {
            // Server ohne APNs-Unterstützung (404) oder offline: beim nächsten Start erneut
        }
    }

    /// Stille Nachricht von cs.ERP
    static func wake(_ reason: String) async -> Bool {
        guard Repo.shared.signedIn else { return false }
        return await Product.wake(reason)
    }

    static func unregister() async {
        let repo = Repo.shared
        guard repo.signedIn, !repo.store.pushToken.isEmpty else { return }
        _ = try? await repo.direct("DELETE", "/api/v1/app/push/apns")
        repo.store.pushToken = ""
    }

    /// Entwicklungs- oder Produktionsumgebung von APNs
    static var environment: String {
        #if DEBUG
        return "development"
        #else
        return "production"
        #endif
    }
}
