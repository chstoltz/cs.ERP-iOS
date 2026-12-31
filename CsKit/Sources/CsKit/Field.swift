import Foundation

/// Ein Eintrag der Dateiablage (GET /api/v1/app/ablage): Posteingang, Kund:innen, Ordner, Dateien – für Dateien-App und Teilen.
public struct AblageItem: Equatable, Sendable, Hashable {
    /// wurzel, posteingang, kunden, kunde:ID, ordner:ID, datei:ID, posteingang:ID
    public let ref: String
    public let parent: String
    public let name: String
    public let folder: Bool
    public let size: Int?
    public let mime: String
    public let modified: Date?
    public let version: String
    /// Hier lassen sich Dateien bzw. Ordner ablegen
    public let write: Bool

    public init(ref: String, parent: String, name: String, folder: Bool, size: Int? = nil, mime: String = "", modified: Date? = nil, version: String = "1", write: Bool = false) {
        self.ref = ref; self.parent = parent; self.name = name; self.folder = folder; self.size = size; self.mime = mime
        self.modified = modified; self.version = version; self.write = write
    }

    public init(json j: JSON) {
        self.init(ref: j.str("ref"), parent: j.str("parent"), name: j.str("name"), folder: j.bool("folder"),
                  size: j["size"].isNull ? nil : j.int("size"), mime: j.str("mime"), modified: j.time("modified"),
                  version: j.str("version").isEmpty ? "1" : j.str("version"), write: j.bool("write"))
    }

    /// Download-Pfad einer Datei (datei:ID bzw. posteingang:ID); nil bei Ordnern
    public var downloadPath: String? {
        guard !folder, let id = ref.split(separator: ":").last.flatMap({ Int($0) }), ref.hasPrefix("datei:") || ref.hasPrefix("posteingang:") else { return nil }
        return "/api/v1/app/ablage/datei/\(id)"
    }

    /// Ziel für neue Dateien: Posteingang, eine Kund:in oder einer ihrer Ordner
    public var acceptsFiles: Bool { folder && write && (ref == "posteingang" || ref.hasPrefix("kunde:") || ref.hasPrefix("ordner:")) }

    /// Liste eines Orts: (self, items)
    public static func page(_ response: JSON) -> (AblageItem?, [AblageItem]) {
        let d = response.obj("data") ?? response
        return (d.obj("self").map { AblageItem(json: $0) }, d.list("items").map { AblageItem(json: $0) })
    }

    public static func listPath(_ ref: String, query: String = "") -> String {
        let enc: (String) -> String = { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        let q = query.trimmingCharacters(in: .whitespaces)
        return "/api/v1/app/ablage?ref=" + enc(ref) + (ref == "kunden" && q.count >= 2 ? "&q=" + enc(q) : "")
    }
}

/// Texte zu Ladesäulen (GET /api/v1/termine/{id}/ladesaeule → hint.stationen) – gleich in App, CarPlay und cs.ERP (Android).
public enum Charging {
    public static func label(_ st: JSON) -> String { [st.str("betreiber"), st.str("adresse")].filter { !$0.isEmpty }.joined(separator: ", ") }

    public static func details(_ st: JSON) -> String {
        var parts = ["\(st.int("entfernung_m")) m"]
        if let kw = st.dbl("max_kw") { parts.append("bis \(Int(kw)) kW") }
        if !st["frei"].isNull { parts.append("\(st.int("frei")) von \(st.int("punkte")) frei") }
        return parts.joined(separator: " · ")
    }

    /// Liste gleich offen zeigen: Akku niedrig bzw. Laden empfohlen
    public static func urgent(_ hint: JSON) -> Bool { hint.bool("laden_empfohlen") || hint.bool("sinnvoll") }
}

extension JSON {
    /// Termin zum Teilen: Zeit, Anliegen, Kund:in, Ort – ohne interne Notizen.
    public var shareText: String {
        var lines: [String] = []
        if let s = time("start") { lines.append(Fmt.day(s) + ", " + Fmt.range(s, time("end"))) }
        for k in ["subject", "customer_name", "location"] where !str(k).isEmpty { lines.append(str(k)) }
        return lines.joined(separator: "\n")
    }

    /// „Losfahren um 9:35 Uhr · Fahrzeit etwa 25 Min.“ – leer, wenn der Server keine Abfahrt kennt oder schon eingecheckt ist.
    public var departText: String {
        guard str("checkin_at").isEmpty, let t = time("depart_at") else { return "" }
        let travel = int("travel_minutes")
        return "Losfahren um \(Fmt.time(t)) Uhr" + (travel > 0 ? " · Fahrzeit etwa \(Fmt.minutes(travel))" : "")
    }
}

/// Adresse einer Seite von cs.ERP, zum Beispiel /einkauf/suche?quelle=1&q=kabel
public struct ServerRef: Equatable, Sendable {
    public let path: String
    public let query: [String: String]
    public var parts: [String] { path.split(separator: "/").map(String.init) }

    public init(_ ref: String) {
        let halves = (ref.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "").split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        path = halves.first ?? ""
        var q: [String: String] = [:]
        for pair in (halves.count > 1 ? halves[1] : "").split(separator: "&") where pair.contains("=") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map { $0.replacingOccurrences(of: "+", with: " ") }
            q[kv[0].removingPercentEncoding ?? kv[0]] = kv[1].removingPercentEncoding ?? kv[1]
        }
        query = q
    }

    /// Schlüssel sortiert: gleiche Auswahl → gleiche Adresse (wichtig für den Zwischenspeicher)
    public static func build(_ path: String, _ query: [String: String]) -> String {
        let enc: (String) -> String = { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        return path + (query.isEmpty ? "" : "?" + query.sorted { $0.key < $1.key }.map { enc($0.key) + "=" + enc($0.value) }.joined(separator: "&"))
    }
}
