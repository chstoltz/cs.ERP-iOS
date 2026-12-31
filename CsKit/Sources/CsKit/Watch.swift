import Foundation

extension JSON {
    /// Eingecheckt und noch nicht ausgecheckt
    public var running: Bool { !str("checkin_at").isEmpty && str("checkout_at").isEmpty }
    /// „Kunde – Betreff“
    public var title: String { [str("customer_name"), str("subject")].filter { !$0.isEmpty }.joined(separator: " – ") }
}

extension Assignments {
    /// Einsätze wie auf der Seite „Einsatz“: Läuft, Heute, Morgen, Erledigt (leere Gruppen fallen weg).
    public static func groups(_ rows: [JSON], now: Date = Date()) -> [(String, [JSON])] {
        let c = Time.calendar
        let today = c.startOfDay(for: now)
        func day(_ a: JSON) -> Date { a.time("start").map { c.startOfDay(for: $0) } ?? today }
        let confirmed = rows.filter { !$0.running && $0.str("status") == "confirmed" }
        return [
            ("Läuft", rows.filter(\.running)),
            ("Heute", confirmed.filter { day($0) <= today }),
            ("Morgen", confirmed.filter { day($0) > today }),
            ("Erledigt", rows.filter { $0.str("status") == "done" && !$0.running }),
        ].filter { !$0.1.isEmpty }
    }

    /// Einchecken möglich: bestätigt, noch nicht eingecheckt, Termin heute oder früher.
    public static func canCheckIn(_ a: JSON, now: Date = Date()) -> Bool {
        let c = Time.calendar
        return a.str("status") == "confirmed" && a.str("checkin_at").isEmpty
            && (a.time("start").map { c.startOfDay(for: $0) <= c.startOfDay(for: now) } ?? true)
    }

    public static func canCheckOut(_ a: JSON) -> Bool { a.str("status") == "confirmed" && a.running }

    /// Nur automatisches Einchecken lässt sich zurücknehmen.
    public static func canUndo(_ a: JSON) -> Bool { canCheckOut(a) && a.str("checkin_source") == "geofence" }
}

/**
 Was die Apple Watch anzeigt. Mit eigenem Zugang stellt die Uhr es selbst aus den Antworten des Servers zusammen
 (`direct`); ohne Zugang bzw. ohne Netz kommt es vom iPhone (WatchConnectivity).
 */
public struct WatchSnapshot: Equatable, Sendable {
    public enum Role: String, Sendable { case none, staff, customer }

    public var role: Role
    public var name: String
    /// Darf ein- und auschecken
    public var write: Bool
    /// Termine, nur die Felder, die die Uhr braucht
    public var items: [JSON]
    /// Noch nicht übertragene Änderungen auf dem iPhone
    public var pending: Int
    public var offline: Bool
    public var at: Date
    /// Dienstwagen (GET /api/v1/app/fahrzeug → data), nur die Werte für die Uhr; nil = kein Fahrzeug
    public var vehicle: JSON?

    public static let vehicleFields = ["soc", "reichweite_km", "eingesteckt", "laedt", "ladeleistung_kw", "restzeit_min", "klima", "aussen_c", "innen_c",
                                       "verriegelt", "abgerufen", "fehler", "funktionen"]

    /// Nur die Werte, die die Uhr zeigt – ohne Bild, Kennzeichen und Standort. Nimmt die Antwort von /api/v1/app/fahrzeug (data)
    /// oder eine schon zusammengefasste Fassung.
    public static func vehicleSummary(_ v: JSON?) -> JSON? {
        guard let v, case .object = v else { return nil }
        var out: JSON = [:]
        for k in ["marke", "modell", "error_text"] where !v.str(k).isEmpty { out[k] = v[k] }
        let s = v.obj("status") ?? v
        for k in vehicleFields where s[k] != .null { out[k] = s[k] }
        return out.keys.isEmpty ? nil : out
    }

    public static let fields = ["id", "start", "end", "customer_name", "customer_phone", "subject", "location", "kind", "status",
                                "checkin_at", "checkout_at", "checkin_source", "pending", "delay_eta", "depart_at", "travel_minutes", "signature"]

    public init(role: Role, name: String = "", write: Bool = false, items: [JSON] = [], pending: Int = 0, offline: Bool = false, at: Date = Date(), vehicle: JSON? = nil) {
        self.vehicle = Self.vehicleSummary(vehicle)
        self.role = role
        self.name = name
        self.write = write
        self.items = items.map { a in
            var out: JSON = [:]
            for k in Self.fields where a[k] != .null { out[k] = a[k] }
            return out
        }
        self.pending = pending
        self.offline = offline
        self.at = at
    }

    public static let signedOut = WatchSnapshot(role: .none)

    /// Mitarbeiter: Einsätze von heute und morgen (aus /api/v1/einsatz, mit eingerechneter Warteschlange).
    public static func staff(name: String, write: Bool, rows: [JSON], pending: Int = 0, offline: Bool = false, at: Date = Date(), vehicle: JSON? = nil) -> WatchSnapshot {
        let shown = rows.filter { ["confirmed", "done"].contains($0.str("status")) }
            .sorted { ($0.time("start") ?? .distantFuture) < ($1.time("start") ?? .distantFuture) }
        return WatchSnapshot(role: .staff, name: name, write: write, items: shown, pending: pending, offline: offline, at: at, vehicle: vehicle)
    }

    /// Kunde: die nächsten bestätigten Termine (aus /api/v1/portal/termine).
    public static func customer(name: String, rows: [JSON], pending: Int = 0, offline: Bool = false, at: Date = Date()) -> WatchSnapshot {
        let next = rows.filter { $0.str("status") == "confirmed" && (($0.time("end") ?? $0.time("start")).map { $0 > at } ?? false) }
            .sorted { ($0.time("start") ?? .distantFuture) < ($1.time("start") ?? .distantFuture) }
        return WatchSnapshot(role: .customer, name: name, items: Array(next.prefix(5)), pending: pending, offline: offline, at: at)
    }

    /// Von der Uhr selbst: Konto aus GET /api/v1/app, Termine aus /api/v1/einsatz bzw. /api/v1/portal/termine, eigene Warteschlange eingerechnet.
    public static func direct(customer: Bool, boot: JSON, rows: [JSON], queue: [Outgoing], offline: Bool, at: Date = Date(), vehicle: JSON? = nil) -> WatchSnapshot {
        let name = boot.obj("user")?.str("name") ?? ""
        let pending = queue.filter { $0.error == nil }
        if customer { return .customer(name: name, rows: rows, pending: pending.count, offline: offline, at: at) }
        let write = boot.obj("scopes")?.str("termine") == "write"
        return .staff(name: name, write: write, rows: rows.map { Assignments.overlay($0, pending) }, pending: pending.count, offline: offline, at: at, vehicle: vehicle)
    }

    public func item(_ id: Int) -> JSON? { items.first { $0.int("id") == id } }

    public var json: JSON {
        var j = CsKit.json(("role", .string(role.rawValue)), ("name", .string(name)), ("write", .bool(write)), ("items", .array(items)),
             ("pending", .number(Double(pending))), ("offline", .bool(offline)), ("at", .string(Time.iso(at))))
        if let vehicle { j["vehicle"] = vehicle }
        return j
    }

    /// Laufender Einsatz (für Arbeitszeit am Handgelenk und Komplikation)
    public var running: JSON? { items.first(where: \.running) }

    /// Nächster bestätigter, noch nicht begonnener Termin ab `now`
    public func next(after now: Date = Date()) -> JSON? {
        items.filter { $0.str("status") == "confirmed" && $0.str("checkin_at").isEmpty && (($0.time("end") ?? $0.time("start")).map { $0 > now } ?? false) }
            .min { ($0.time("start") ?? .distantFuture) < ($1.time("start") ?? .distantFuture) }
    }

    public init(json j: JSON) {
        self.init(role: Role(rawValue: j.str("role")) ?? .none, name: j.str("name"), write: j.bool("write"), items: j.list("items"),
                  pending: j.int("pending"), offline: j.bool("offline"), at: j.time("at") ?? Date(), vehicle: j.obj("vehicle"))
    }

    public init?(data: Data?) {
        guard let data, let j = try? JSON(parsing: data) else { return nil }
        self.init(json: j)
    }
}

/// Anfrage der Uhr an das iPhone.
public struct WatchRequest: Equatable, Sendable {
    /// `pair`: die Uhr bittet das iPhone um einen Einmal-Code, um sich selbst mit cs.ERP zu verbinden.
    /// `late`: „Ich verspäte mich“ um `minutes`
    public enum Action: String, Sendable { case refresh, checkIn = "checkin", checkOut = "checkout", undo, pair, late }

    public var action: Action
    public var id: Int
    public var notes: String
    public var minutes: Int

    public init(_ action: Action, id: Int = 0, notes: String = "", minutes: Int = 0) { self.action = action; self.id = id; self.notes = notes; self.minutes = minutes }

    /// Die Änderung für die Warteschlange (gleiche Pfade und Felder wie die iPhone-App). nil = keine Änderung
    public func outgoing(title: String, at: Date = Date(), id queueId: Int = 0) -> Outgoing? {
        let key = UUID().uuidString
        switch action {
        case .checkIn:
            return Outgoing(id: queueId, key: key, method: "POST", path: "/api/v1/termine/\(id)/einchecken",
                            body: json(("at", .string(Time.iso(at))), ("source", .string("manual"))), title: "Einchecken: \(title)", ref: "checkin:\(id)", created: at)
        case .checkOut:
            return Outgoing(id: queueId, key: key, method: "POST", path: "/api/v1/termine/\(id)/auschecken",
                            body: json(("at", .string(Time.iso(at))), ("notes", .string(notes.trimmingCharacters(in: .whitespacesAndNewlines)))),
                            title: "Auschecken: \(title)", ref: "checkout:\(id)", created: at)
        case .undo:
            return Outgoing(id: queueId, key: key, method: "POST", path: "/api/v1/termine/\(id)/einchecken/zuruecknehmen", body: [:],
                            title: "Einchecken zurücknehmen", ref: "undo:\(id)", created: at)
        case .late:
            guard minutes > 0 else { return nil }
            return Outgoing(id: queueId, key: key, method: "POST", path: "/api/v1/termine/\(id)/verspaetung", body: json(("minutes", .number(Double(minutes)))),
                            title: "Verspätung: \(title)", ref: "late:\(id)", created: at)
        case .refresh, .pair:
            return nil
        }
    }

    public init(message: [String: Any]) {
        action = Action(rawValue: message["action"] as? String ?? "") ?? .refresh
        id = message["id"] as? Int ?? 0
        notes = message["notes"] as? String ?? ""
        minutes = message["minutes"] as? Int ?? 0
    }

    public var message: [String: Any] { ["action": action.rawValue, "id": id, "notes": notes, "minutes": minutes] }
}

/// Antwort des iPhones: Ergebnis als Text und der neue Stand.
public struct WatchReply: Equatable, Sendable {
    public var ok: Bool
    public var text: String
    public var snapshot: WatchSnapshot?
    /// Antwort auf `pair`: Server und Einmal-Code (10 Minuten gültig, nur einmal einlösbar) – nie das Token des iPhones
    public var server: String
    public var code: String
    /// Kontoart für die Uhr: staff oder customer
    public var kind: String

    public init(ok: Bool, text: String = "", snapshot: WatchSnapshot? = nil, server: String = "", code: String = "", kind: String = "") {
        self.ok = ok; self.text = text; self.snapshot = snapshot; self.server = server; self.code = code; self.kind = kind
    }

    public init(message: [String: Any]) {
        ok = message["ok"] as? Bool ?? false
        text = message["text"] as? String ?? ""
        snapshot = WatchSnapshot(data: message["snapshot"] as? Data)
        server = message["server"] as? String ?? ""
        code = message["code"] as? String ?? ""
        kind = message["kind"] as? String ?? ""
    }

    public var message: [String: Any] {
        var m: [String: Any] = ["ok": ok, "text": text]
        if let snapshot { m["snapshot"] = snapshot.json.data() }
        if !code.isEmpty { m["server"] = server; m["code"] = code; m["kind"] = kind }
        return m
    }

    /// Ergebnis einer Änderung über die Warteschlange als Text für die Uhr.
    public static func from(_ sent: Sent, done: String) -> WatchReply {
        switch sent {
        case .done: return WatchReply(ok: true, text: done)
        case .queued: return WatchReply(ok: true, text: "Vorgemerkt – wird gesendet, sobald das iPhone online ist.")
        case .rejected(let message, _): return WatchReply(ok: false, text: message)
        }
    }
}
