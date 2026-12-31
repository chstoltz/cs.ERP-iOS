import Foundation
import Observation
import UIKit
import CsKit

/// Angemeldetes Konto (aus GET /api/v1/app, auch offline verfügbar).
struct Session {
    let customer: Bool
    let boot: JSON

    var user: JSON { boot.obj("user") ?? [:] }
    var userId: Int { user.int("id") }
    var name: String { user.str("name") }
    private var scopes: JSON { boot.obj("scopes") ?? [:] }
    func reads(_ area: String) -> Bool { !scopes.str(area).isEmpty }
    func writes(_ area: String) -> Bool { scopes.str(area) == "write" }
    var company: JSON { boot.obj("company") ?? [:] }
    var geofence: JSON? { !customer && writes("termine") ? boot.obj("geofence") : nil }
    /// Live-Anfahrt für Kunden eingeschaltet: {minutes_before}
    var tracking: JSON? { !customer && writes("termine") ? boot.obj("tracking") : nil }
    /// Push-Ereignis eingeschaltet?
    func event(_ key: String) -> Bool { boot.obj("push")?.list("events").first { $0.str("key") == key }?.bool("on", true) ?? true }
    /// Telefonieren in der App von der Verwaltung freigegeben
    var softphone: Bool { !customer && boot.bool("softphone") }
    var maxFileBytes: Int { boot.int("max_file_bytes", 10_000_000) }
    /// Eigener Dienstwagen über den Renault-Monitor verbunden (Karte auf „Einsatz“)
    var vehicle: Bool { !customer && boot.bool("vehicle") }
}

/**
 Zugriff auf cs.ERP wie `Repo` in cs.ERP (Android): Lesen mit Zwischenspeicher, jede Änderung über die Warteschlange (offline
 vorgemerkt, mit Idempotency-Key nie doppelt ausgeführt).
 */
@MainActor @Observable
final class Repo {
    static let shared = Repo()

    let store = Store()
    let db = Db()
    private var token: String?

    /// nil = nicht angemeldet
    private(set) var session: Session?
    /// Zählt bei jeder Änderung hoch; offene Ansichten laden dann neu.
    private(set) var version = 0
    private(set) var outbox: [Outgoing] = []
    private(set) var online = true
    private var sending = false

    var signedIn: Bool { token != nil }
    var api: Api { Api(server: store.server, token: token) }

    private init() {
        Api.userAgent = "\(AppIds.name)/\(AppInfo.version)"
        token = store.token
        if let token {
            if store.kind.isEmpty {
                // App gelöscht und neu installiert: der Schlüsselbund überlebt, Server und Kontoart nicht
                self.token = nil
                store.dropToken()
            } else if (store.kind == "customer") != Product.customer {
                refuse(token)
            }
        }
        session = loadSession()
        outbox = db.outbox()
    }

    /// Konto der anderen App (vor der Trennung in cs.ERP MA und cs.ERP hier angemeldet): Gerät beim Server austragen, alles löschen.
    private func refuse(_ old: String) {
        let api = Api(server: store.server, token: old)
        Task { _ = try? await api.call("POST", "/api/v1/app/trennen") }
        token = nil
        store.clear()
        db.clear()
        store.signedOutReason = Product.wrongAccount
    }

    private func loadSession() -> Session? { token == nil ? nil : Session(customer: store.kind == "customer", boot: store.boot ?? [:]) }

    func touched() { version += 1; WatchLink.changed() }
    private func outboxChanged() { outbox = db.outbox(); WatchLink.changed() }

    // MARK: Anmelden und Abmelden

    private var device: String { UIDevice.current.model }

    /// data der Antwort: {status: ok, …} (dann angemeldet) oder {status: 2fa, challenge, methods}
    func signIn(server: String, path: String, body: JSON) async throws -> JSON {
        var b = body
        b["device"] = .string(device)
        b["app"] = .string(Product.customer ? "kunden" : "team")            // der Server lehnt das falsche Konto ab, ohne den QR-Code zu verbrauchen
        let data = try await Api(server: server, token: nil).call("POST", "/api/v1/app/\(path)", body: b)["data"]
        if data.str("status") == "ok" && (data.str("kind") == "customer") != Product.customer {
            // Älterer Server ohne diese Prüfung: Gerät gleich wieder austragen
            _ = try? await Api(server: server, token: data.str("token")).call("POST", "/api/v1/app/trennen")
            throw ApiError(403, Product.wrongAccount)
        }
        if data.str("status") == "ok" { try await connected(server: server, newToken: data.str("token"), kind: data.str("kind")) }
        return data
    }

    private func connected(server: String, newToken: String, kind: String) async throws {
        let boot = try await Api(server: server, token: newToken).get("/api/v1/app")["data"]
        // Vorgemerktes überlebt nur die erneute Anmeldung desselben Kontos am selben Server
        let same = store.server == server && store.boot?.obj("user")?.int("id") == boot.obj("user")?.int("id")
        if !same { wipe() }
        store.signIn(server: server, token: newToken, kind: kind)
        store.boot = boot
        token = newToken
        session = loadSession()
        touched()
        Background.connected()
    }

    private func wipe() {
        store.clear()
        db.clear()
        outboxChanged()
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory)
    }

    func signOut() async {
        await Background.disconnecting()
        _ = try? await api.call("POST", "/api/v1/app/trennen")           // offline: Gerät lässt sich in cs.ERP trennen
        Background.stop()
        token = nil
        wipe()
        session = nil
        touched()
    }

    /// App zurücksetzen: beim Server abmelden (falls erreichbar), dann alles löschen – wie nach einer Neuinstallation.
    func reset() async {
        if token != nil {
            await Background.disconnecting()
            _ = try? await withTimeout(5) { try await self.api.call("POST", "/api/v1/app/trennen") }
        }
        Background.stop()
        token = nil
        db.clear()
        store.reset()
        outboxChanged()
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory)
        URLCache.shared.removeAllCachedResponses()
        session = nil
        touched()
    }

    /// Der Server kennt das Token nicht mehr (getrennt, Konto gesperrt …). Vorgemerktes bleibt für die erneute Anmeldung liegen.
    private func expired(_ message: String) {
        guard token != nil else { return }
        token = nil
        store.dropToken()
        store.signedOutReason = message
        Background.stop()
        session = nil
        Notifier.signedOut(message)
    }

    // MARK: Lesen

    private func guarded<T>(_ block: () async throws -> T) async throws -> T {
        do {
            let r = try await block()
            online = true
            return r
        } catch let e as Offline {
            online = e.serverError
            throw e
        } catch let e as ApiError {
            online = true
            if e.status == 401 { expired(e.message) }
            throw e
        }
    }

    func cached(_ path: String) -> (JSON, Date)? { db.cached(path) }

    /// Vom Server laden und zwischenspeichern.
    func fetch(_ path: String) async throws -> JSON {
        let used = token
        return try await guarded {
            do {
                let json = try await api.get(path)
                if used == token { db.cache(path, json) }                   // inzwischen abgemeldet: nichts mehr ablegen
                if path == Product.watchPath { WatchLink.changed() }
                return json
            } catch let e as ApiError where e.status == 404 || e.status == 403 {
                db.uncache(path)                                           // gelöscht oder kein Recht mehr
                throw e
            }
        }
    }

    func refreshSession() async throws {
        let data = try await fetch("/api/v1/app")["data"]
        store.boot = data
        if token != nil { session = loadSession() }
    }

    func direct(_ method: String, _ path: String, body: JSON? = nil) async throws -> JSON {
        try await guarded { try await api.call(method, path, body: body) }
    }

    /// Aktion einer Server-Seite: sofort, nie über die Warteschlange. Der Schlüssel schützt vor doppelter Ausführung.
    func action(_ method: String, _ path: String, body: JSON, files: [URL] = []) async throws -> JSON {
        guard path.hasPrefix("/api/v1/") else { throw ApiError(0, "Unerwartete Adresse") }
        return try await guarded { try await api.call(method, path, body: method == "DELETE" && body.keys.isEmpty ? nil : body, files: files.map { Upload($0) }, key: UUID().uuidString, field: "file") }
    }

    /// Rohdaten laden (z. B. GiroCode-Bild), ohne sie abzulegen.
    func bytes(_ path: String) async throws -> Data {
        try await guarded { try await api.bytes(path) }
    }

    /// Datei laden (PDF, Anhang) und im temporären Ordner ablegen.
    func file(_ path: String, name: String) async throws -> URL {
        let data = try await guarded { try await api.bytes(path) }
        let safe = String(name.map { $0.isLetter || $0.isNumber || ". _-".contains($0) ? $0 : "_" }).suffix(80)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("view/\(abs(path.hashValue))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(safe.isEmpty ? "datei" : String(safe))
        try data.write(to: url, options: .completeFileProtection)
        return url
    }

    // MARK: Ändern

    /// Jede Änderung läuft über die Warteschlange und wird sofort gesendet; ohne Netz bleibt sie liegen und geht später raus.
    func send(_ method: String, _ path: String, body: JSON, title: String, ref: String = "", files: [URL] = []) async -> Sent {
        let key = UUID().uuidString
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("erpel/outbox/\(key)")
        var stored: [String] = []
        if !files.isEmpty {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for f in files {
                let target = dir.appendingPathComponent(f.lastPathComponent)
                try? FileManager.default.copyItem(at: f, to: target)
                stored.append(target.path)
            }
        }
        let id = db.enqueue(key: key, method: method, path: path, body: body, files: stored, title: title, ref: ref)
        outboxChanged()
        let results = await flush()
        if let r = results[id] {
            if case .rejected = r { discard(id) }
            return r
        }
        Background.whenOnline()
        return .queued
    }

    /// Warteschlange der Reihe nach senden. Ergebnis je gesendetem Eintrag
    @discardableResult
    func flush() async -> [Int: Sent] {
        guard !sending else { return [:] }
        sending = true
        defer { sending = false }
        var results: [Int: Sent] = [:]
        for item in db.outbox() where item.error == nil {
            guard token != nil else { break }
            do {
                let json = try await guarded { try await api.call(item.method, item.path, body: item.body, files: item.files.map { Upload(URL(fileURLWithPath: $0)) }, key: item.key) }
                remove(item)
                if Assignments.kinds.contains(String(item.ref.split(separator: ":").first ?? "")), let data = json.obj("data") { updateAssignment(data) }
                results[item.id] = .done(json.obj("data"))
            } catch let e as ApiError {
                if e.status == 401 { break }
                db.update(item.id) { $0.error = e.message; $0.attempts = 0 }
                results[item.id] = .rejected(message: e.message, field: e.field)
            } catch let e as Offline {
                if !e.serverError { break }
                // Der Server verschluckt sich an genau dieser Anfrage: nach einigen Versuchen nicht länger alles aufhalten
                db.update(item.id) { $0.attempts += 1 }
                if item.attempts + 1 < Self.maxAttempts { break }
                db.update(item.id) { $0.error = e.message; $0.attempts = 0 }
                results[item.id] = .rejected(message: e.message, field: "")
            } catch {
                break
            }
        }
        outboxChanged()
        if results.values.contains(where: { if case .done = $0 { return true }; return false }) { touched() }
        return results
    }

    private func remove(_ item: Outgoing) {
        db.remove(item.id)
        if let first = item.files.first { try? FileManager.default.removeItem(at: URL(fileURLWithPath: first).deletingLastPathComponent()) }
    }

    func discard(_ id: Int) {
        if let item = db.outbox().first(where: { $0.id == id }) { remove(item) }
        outboxChanged()
        touched()
    }

    func retry(_ id: Int) async {
        db.update(id) { $0.error = nil; $0.attempts = 0 }
        outboxChanged()
        await flush()
    }

    static let maxAttempts = 8

    // MARK: Einsätze

    /// Antwort auf Ein-/Auschecken sofort in die zwischengespeicherten Einsätze übernehmen.
    private func updateAssignment(_ data: JSON) {
        let path = "/api/v1/einsatz"
        guard let (cached, at) = db.cached(path), let merged = Assignments.merge(cached, data) else { return }
        db.cache(path, merged, at: at)
    }

    func overlay(_ appointment: JSON) -> JSON { Assignments.overlay(appointment, outbox) }

    static func upcomingPath(_ today: Date = Date()) -> String {
        let c = Time.calendar
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let from = f.string(from: c.date(byAdding: .day, value: -1, to: today)!)
        let to = f.string(from: c.date(byAdding: .day, value: 15, to: today)!)
        return "/api/v1/termine?from=\(from)&to=\(to)&limit=200"
    }
}

/// Höchstens `seconds` warten.
func withTimeout<T: Sendable>(_ seconds: Double, _ block: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { g in
        g.addTask { try await block() }
        g.addTask { try await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); throw Offline() }
        let r = try await g.next()!
        g.cancelAll()
        return r
    }
}
