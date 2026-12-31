import Foundation
import Observation
@preconcurrency import WatchConnectivity
import CsKit

/// Eigenes Konto der Uhr: Server, Kontoart und Startdaten (GET /api/v1/app); das Token liegt im Schlüsselbund der Uhr.
struct WatchAccount: Codable, Equatable {
    var server: String
    var kind: String
    var boot: JSON
    var customer: Bool { kind == "customer" }
}

/**
 Datenquelle der Uhr.
 - Mit eigenem Zugang (`account`) spricht die Uhr selbst mit cs.ERP – über WLAN, Mobilfunk oder das iPhone, ohne dass die App
   auf dem iPhone laufen muss. Änderungen ohne Netz kommen in eine eigene Warteschlange (mit Idempotency-Key, nie doppelt).
 - Den Zugang holt sie sich einmalig über das iPhone (Einmal-Code, das Token des iPhones bleibt dort) oder per Anmeldung auf der Uhr.
 - Ohne eigenen Zugang zeigt sie wie bisher, was das iPhone schickt.
 */
@MainActor @Observable
final class Phone {
    static let shared = Phone()

    private(set) var snapshot: WatchSnapshot
    /// Schon einmal etwas vom iPhone bekommen?
    private(set) var known: Bool
    private(set) var busy = false
    private(set) var reachable = false
    private(set) var account: WatchAccount?
    /// Ergebnis der letzten Aktion
    var notice: String?

    private var queue: [Outgoing]
    private var rows: [JSON]
    private var vehicleData: JSON?
    private var offline = false

    private static let key = "snapshot"
    private static let keychain = AppIds.bundle + ".watch"
    private let delegate = PhoneDelegate()
    private let defaults = UserDefaults.standard

    #if KUNDEN
    static let customer = true
    private static let wrongAccount = "cs.ERP ist für Kund:innen. Für Mitarbeiter:innen gibt es cs.ERP MA."
    #else
    static let customer = false
    private static let wrongAccount = "cs.ERP MA ist für Mitarbeiter:innen. Für Kund:innen gibt es cs.ERP."
    #endif

    var direct: Bool { account != nil }
    /// Nach „Abmelden“ nicht von selbst wieder über das iPhone verbinden
    private var manualSignOut: Bool {
        get { defaults.bool(forKey: "signed_out") }
        set { defaults.set(newValue, forKey: "signed_out") }
    }

    private init() {
        Api.userAgent = "\(AppIds.name) Watch"
        let saved = WatchSnapshot(data: defaults.data(forKey: Self.key))
        snapshot = saved ?? .signedOut
        known = saved != nil
        queue = (defaults.data(forKey: "queue")).flatMap { try? JSONDecoder().decode([Outgoing].self, from: $0) } ?? []
        rows = (defaults.data(forKey: "rows")).flatMap { try? JSON(parsing: $0) }?.objects ?? []
        if let data = defaults.data(forKey: "account"), let a = try? JSONDecoder().decode(WatchAccount.self, from: data),
           a.customer == Self.customer, Keychain.read(service: Self.keychain, account: "token") != nil {
            account = a
            rebuild()
        }
    }

    private var api: Api? {
        guard let account, let token = Keychain.read(service: Self.keychain, account: "token") else { return nil }
        return Api(server: account.server, token: token)
    }

    private var path: String { account?.customer == true ? "/api/v1/portal/termine" : "/api/v1/einsatz" }

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = delegate
        WCSession.default.activate()
    }

    /// Übersicht vom iPhone – nur maßgeblich, solange die Uhr keinen eigenen Zugang hat.
    func received(_ s: WatchSnapshot) {
        known = true
        guard !direct else { return }
        snapshot = s
        defaults.set(s.json.data(), forKey: Self.key)
        Complication.publish(s)
    }

    func reachability(_ value: Bool) {
        reachable = value
        if value && account == nil && !manualSignOut { Task { await pair(quiet: true) } }
    }

    // MARK: Laden

    /// Neuen Stand holen: mit eigenem Zugang direkt vom Server, sonst vom iPhone.
    func refresh() async {
        if direct {
            await load()
            return
        }
        if WCSession.default.activationState == .activated, let s = WatchSnapshot(data: WCSession.default.receivedApplicationContext["snapshot"] as? Data),
           s.at > snapshot.at || !known {
            received(s)
        }
        guard reachable else { return }
        if !manualSignOut { await pair(quiet: true) }
        if !direct { _ = await phoneRequest(WatchRequest(.refresh)) }
    }

    private func load() async {
        guard let api, var acc = account else { return }
        await flush()
        do {
            acc.boot = try await api.get("/api/v1/app")["data"]
            rows = try await api.get(path).list("data")
            if !acc.customer && acc.boot.bool("vehicle") { vehicleData = try? await api.get("/api/v1/app/fahrzeug")["data"] } else { vehicleData = nil }
            account = acc
            offline = false
            save()
        } catch let e as ApiError where e.status == 401 {
            forget()
            notice = "Die Uhr wurde in cs.ERP getrennt. Bitte erneut verbinden."
            return
        } catch {
            offline = true
        }
        rebuild()
    }

    private func rebuild() {
        guard let account else { return }
        snapshot = .direct(customer: account.customer, boot: account.boot, rows: rows, queue: queue, offline: offline, vehicle: vehicleData)
        defaults.set(snapshot.json.data(), forKey: Self.key)
        Complication.publish(snapshot)
    }

    /// Klima bzw. Laden (nur mit eigenem Zugang; ohne Netz nicht vorgemerkt – das Auto soll nicht später unerwartet starten)
    func vehicle(_ typ: String) async {
        guard let api, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let r = try await api.call("POST", "/api/v1/app/fahrzeug/aktion", body: ["typ": .string(typ)])
            notice = r.obj("data")?.str("message") ?? "Auftrag gesendet."
            vehicleData = try? await api.get("/api/v1/app/fahrzeug?aktualisieren=1")["data"]
            rebuild()
        } catch {
            notice = error.localizedDescription
        }
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(account), forKey: "account")
        defaults.set(try? JSONEncoder().encode(queue), forKey: "queue")
        defaults.set(JSON.array(rows).data(), forKey: "rows")
    }

    // MARK: Ändern

    /// Aktion ausführen (direkt oder über das iPhone). true = erledigt oder vorgemerkt
    @discardableResult
    func send(_ request: WatchRequest, quiet: Bool = false) async -> Bool {
        guard !busy else { return false }
        guard direct else {
            let reply = await phoneRequest(request, quiet: quiet)
            return reply.ok
        }
        guard let a = snapshot.item(request.id), let o = request.outgoing(title: a.title, id: (queue.map(\.id).max() ?? 0) + 1) else { return false }
        busy = true
        defer { busy = false }
        queue.append(o)
        save()
        rebuild()
        let result = await deliver(o)
        switch result {
        case .done:
            notice = Self.doneText(request)
            await load()
            return true
        case .queued:
            offline = true
            rebuild()
            notice = "Vorgemerkt – wird gesendet, sobald die Uhr wieder Verbindung hat."
            return true
        case .rejected(let message, _):
            notice = message
            await load()
            return false
        }
    }

    private static func doneText(_ r: WatchRequest) -> String {
        switch r.action {
        case .checkIn: return "Eingecheckt um \(Fmt.time(Date()))."
        case .checkOut: return "Ausgecheckt um \(Fmt.time(Date()))."
        case .undo: return "Einchecken zurückgenommen."
        case .late: return "Kundenseite benachrichtigt: \(r.minutes) Minuten später."
        case .refresh, .pair: return ""
        }
    }

    /// Ein Eintrag der Warteschlange zum Server; angekommen oder abgelehnt verlässt er die Schlange.
    private func deliver(_ o: Outgoing) async -> Sent {
        guard let api else { return .queued }
        do {
            let d = try await api.call(o.method, o.path, body: o.body, key: o.key)
            queue.removeAll { $0.key == o.key }
            save()
            return .done(d.obj("data"))
        } catch let e as ApiError {
            queue.removeAll { $0.key == o.key }
            save()
            if e.status == 401 { forget() }
            return .rejected(message: e.message, field: e.field)
        } catch {
            return .queued
        }
    }

    /// Vorgemerktes der Reihe nach senden; ohne Verbindung beim ersten Eintrag aufhören.
    private func flush() async {
        for o in queue {
            if case .queued = await deliver(o) { offline = true; return }
        }
    }

    // MARK: Verbinden und Abmelden

    /// Zugang über das iPhone: Einmal-Code holen und selbst einlösen.
    func pair(quiet: Bool = false) async {
        guard account == nil, reachable, !busy else {
            if !quiet && !reachable { notice = "iPhone nicht erreichbar. Bitte das iPhone in die Nähe holen." }
            return
        }
        let reply = await phoneRequest(WatchRequest(.pair), quiet: true)
        guard reply.ok, !reply.code.isEmpty else {
            if !quiet { notice = reply.text.isEmpty ? "Die App auf dem iPhone ist nicht mit cs.ERP verbunden." : reply.text }
            return
        }
        do {
            _ = try await signIn(server: reply.server, path: "verbinden", body: ["code": .string(reply.code)])
        } catch {
            if !quiet { notice = error.localizedDescription }
        }
    }

    /// Anmelden bzw. Code einlösen (POST /api/v1/app/…). Antwort mit status ok (verbunden) oder 2fa (Code nötig).
    func signIn(server: String, path: String, body: JSON) async throws -> JSON {
        busy = true
        defer { busy = false }
        var b = body
        b["device"] = "Apple Watch"
        b["app"] = .string(Self.customer ? "kunden" : "team")
        let data = try await Api(server: server, token: nil).call("POST", "/api/v1/app/\(path)", body: b)["data"]
        guard data.str("status") == "ok" else { return data }
        let token = data.str("token")
        guard (data.str("kind") == "customer") == Self.customer else {
            // Älterer Server ohne diese Prüfung: Gerät gleich wieder austragen
            _ = try? await Api(server: server, token: token).call("POST", "/api/v1/app/trennen")
            throw ApiError(403, Self.wrongAccount)
        }
        let boot = try await Api(server: server, token: token).get("/api/v1/app")["data"]
        Keychain.write(token, service: Self.keychain, account: "token")
        account = WatchAccount(server: server, kind: data.str("kind"), boot: boot)
        manualSignOut = false
        queue = []
        rows = []
        save()
        rebuild()
        await load()
        return data
    }

    /// Uhr in cs.ERP trennen und alles Lokale löschen; das iPhone bleibt verbunden.
    func signOut() async {
        busy = true
        if let api { _ = try? await api.call("POST", "/api/v1/app/trennen") }
        busy = false
        forget()
        manualSignOut = true
    }

    private func forget() {
        Keychain.delete(service: Self.keychain, account: "token")
        account = nil
        queue = []
        rows = []
        offline = false
        for k in ["account", "queue", "rows", Self.key] { defaults.removeObject(forKey: k) }
        let fromPhone = WCSession.isSupported() ? WCSession.default.receivedApplicationContext["snapshot"] as? Data : nil
        snapshot = WatchSnapshot(data: fromPhone) ?? .signedOut
    }

    // MARK: iPhone

    /// Anfrage an die App auf dem iPhone (Übersicht, Aktionen ohne eigenen Zugang, Einmal-Code).
    private func phoneRequest(_ request: WatchRequest, quiet: Bool = true) async -> WatchReply {
        guard WCSession.default.activationState == .activated, WCSession.default.isReachable else {
            if !quiet { notice = "iPhone nicht erreichbar. Bitte das iPhone in die Nähe holen." }
            return WatchReply(ok: false)
        }
        busy = true
        defer { busy = false }
        let reply: WatchReply = await withCheckedContinuation { c in
            WCSession.default.sendMessage(request.message, replyHandler: { m in
                c.resume(returning: WatchReply(message: m))
            }, errorHandler: { _ in
                c.resume(returning: WatchReply(ok: false, text: "Das iPhone hat nicht geantwortet."))
            })
        }
        if let s = reply.snapshot { received(s) }
        if (!quiet || !reply.ok) && !reply.text.isEmpty && request.action != .pair { notice = reply.text }
        return reply
    }
}

private final class PhoneDelegate: NSObject, WCSessionDelegate {
    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let s = WatchSnapshot(data: session.receivedApplicationContext["snapshot"] as? Data)
        let reachable = session.isReachable
        Task { @MainActor in
            if let s { Phone.shared.received(s) }
            Phone.shared.reachability(reachable)
            if reachable || Phone.shared.direct { await Phone.shared.refresh() }
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let s = WatchSnapshot(data: context["snapshot"] as? Data) else { return }
        Task { @MainActor in Phone.shared.received(s) }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in Phone.shared.reachability(reachable) }
    }
}
