import Foundation

/// Eine Änderung, die (noch) zum Server muss. `ref` „art:id“ verknüpft sie mit einem Datensatz (z. B. „checkin:5“).
public struct Outgoing: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    public var key: String
    public var method: String
    public var path: String
    public var body: JSON
    public var files: [String]
    public var title: String
    public var ref: String
    public var created: Date
    public var attempts: Int
    public var error: String?

    public init(id: Int, key: String, method: String, path: String, body: JSON, files: [String] = [], title: String, ref: String = "",
                created: Date = Date(), attempts: Int = 0, error: String? = nil) {
        self.id = id; self.key = key; self.method = method; self.path = path; self.body = body; self.files = files
        self.title = title; self.ref = ref; self.created = created; self.attempts = attempts; self.error = error
    }
}

/// Ergebnis einer Änderung: angekommen, für später vorgemerkt oder vom Server abgelehnt.
public enum Sent: Equatable, Sendable {
    case done(JSON?)
    case queued
    case rejected(message: String, field: String)
}

/// Einsätze offline richtig anzeigen (wie `Assignments` in cs.ERP (Android)).
public enum Assignments {
    /// Warteschlangen-Einträge, die einen Einsatz ändern
    public static let kinds: Set<String> = ["checkin", "checkout", "undo"]

    /// Noch nicht übertragenes Ein-/Auschecken in einen Termin einrechnen.
    public static func overlay(_ appointment: JSON, _ pending: [Outgoing]) -> JSON {
        let id = appointment.int("id")
        let mine = pending.filter { $0.error == nil && $0.ref.split(separator: ":").last.map(String.init) == "\(id)" }
        guard !mine.isEmpty else { return appointment }
        var out = appointment
        for p in mine {
            switch p.ref.split(separator: ":").first.map(String.init) ?? "" {
            case "checkin": out["checkin_at"] = .string(p.body.str("at")); out["checkin_source"] = .string(p.body.str("source"))
            case "checkout": out["checkout_at"] = .string(p.body.str("at")); out["work_notes"] = .string(p.body.str("notes")); out["status"] = "done"
            case "undo": out["checkin_at"] = .null; out["checkin_source"] = .null
            default: break
            }
        }
        out["pending"] = true
        return out
    }

    /// Felder aus `data` in den gleichnamigen Termin der Liste übernehmen; Ort und Zuständigkeit bleiben. nil = nicht gefunden
    public static func merge(_ list: JSON, _ data: JSON) -> JSON? {
        let id = data.int("id")
        guard id > 0, case .array(var rows) = list["data"], let i = rows.firstIndex(where: { $0.int("id") == id }) else { return nil }
        for k in data.keys { rows[i][k] = data[k] }
        var out = list
        out["data"] = .array(rows)
        return out
    }
}

/// Inhalt des QR-Codes aus cs.ERP („App verbinden“).
public enum QrPayload: Equatable {
    case pair(server: String, code: String)
    case invalid(String)

    public static func parse(_ text: String, debug: Bool = false) -> QrPayload {
        guard let j = try? JSON(parsing: text), j.str("app") == "erpel" else { return .invalid("Das ist kein QR-Code aus cs.ERP.") }
        if j.int("v") != 2 { return .invalid("Das ist ein API-Token. Bitte den QR-Code unter „App verbinden“ benutzen.") }
        guard let server = Api.normalizeServer(j.str("server"), debug: debug), !j.str("code").isEmpty else { return .invalid("Der QR-Code ist unvollständig.") }
        return .pair(server: server, code: j.str("code"))
    }
}
