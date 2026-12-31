import Foundation

/// Ein Termin für das Widget „Nächster Einsatz“ – nur was angezeigt wird, keine Geheimnisse.
public struct NextVisit: Codable, Equatable, Sendable {
    public let id: Int
    public let start: Date?
    public let end: Date?
    public let checkin: Date?
    public let subject: String
    public let place: String

    public init(id: Int, start: Date?, end: Date?, checkin: Date?, subject: String, place: String) {
        self.id = id
        self.start = start
        self.end = end
        self.checkin = checkin
        self.subject = subject
        self.place = place
    }

    /// Bis wann der Termin im Widget steht (Ende, sonst eine Stunde nach Beginn).
    public var until: Date? { end ?? start?.addingTimeInterval(3600) }

    /// Die nächsten bestätigten, noch nicht beendeten Termine (Mitarbeiter: nur eigene), laufende zuerst.
    public static func upcoming(_ rows: [JSON], customer: Bool, userId: Int, now: Date = Date(), limit: Int = 6) -> [NextVisit] {
        // In Schritten: als eine Kette braucht der Compiler von Xcode 26 zu lange für die Typprüfung
        let open = rows.filter { (a: JSON) -> Bool in
            a.str("status") == "confirmed" && a.str("checkout_at").isEmpty && (customer || a.int("assigned_to") == userId)
        }
        let visits = open.map { (a: JSON) -> NextVisit in
            let place = [a.str("customer_name"), a.str("location")].filter { !$0.isEmpty }.joined(separator: " · ")
            return NextVisit(id: a.int("id"), start: a.time("start"), end: a.time("end"), checkin: a.time("checkin_at"),
                             subject: a.str("subject"), place: place)
        }
        // Laufende zuerst, dann nach Beginn
        func order(_ v: NextVisit) -> Date { v.checkin != nil ? Date.distantPast : v.start ?? Date.distantFuture }
        let current = visits.filter { (v: NextVisit) -> Bool in (v.until ?? Date.distantPast) > now }
        let sorted = current.sorted { (x: NextVisit, y: NextVisit) -> Bool in order(x) < order(y) }
        return Array(sorted.prefix(limit))
    }

    /// Welcher Termin zum Zeitpunkt `at` angezeigt wird.
    public static func current(_ list: [NextVisit], at: Date) -> NextVisit? {
        list.first { ($0.until ?? .distantPast) > at }
    }

    public static func encode(_ list: [NextVisit]) -> String {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return (try? e.encode(list)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    public static func decode(_ text: String?) -> [NextVisit] {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return text.flatMap { try? d.decode([NextVisit].self, from: Data($0.utf8)) } ?? []
    }
}
