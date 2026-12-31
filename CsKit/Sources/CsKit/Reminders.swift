import Foundation

/// Eine Erinnerung; `tag` entspricht der Kennung, mit der auch cs.ERP seine Push-Nachricht schickt (doppelte werden so erkannt).
public struct Reminder: Equatable, Sendable {
    public let tag: String
    public let at: Date
    public let until: Date
    public let title: String
    public let body: String
    public let url: String
}

/// Welche Erinnerungen wann fällig sind (wie `Reminders` in cs.ERP (Android)).
public enum Reminders {
    public static func tag(_ id: Int, _ start: Date, _ kind: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyMMddHHmm"
        return "t\(id)-\(f.string(from: start))-\(kind)"
    }

    /// - Parameters:
    ///   - minutesBefore: 0 = keine Erinnerung kurz vorher
    ///   - eveTime: „HH:MM“ oder „“ = keine am Vortag
    ///   - events: eigene Push-Ereignisse; abgeschaltete Erinnerungen meldet auch die App nicht
    public static func plan(_ appointments: [JSON], customer: Bool, userId: Int, minutesBefore: Int, eveTime: String,
                            events: [String: Bool] = [:]) -> [Reminder] {
        let cal = Time.calendar
        let mine = appointments.filter { $0.str("status") == "confirmed" && $0.time("start") != nil && $0.str("checkin_at").isEmpty
            && (customer || $0.int("assigned_to") == userId) }
        let parts = eveTime.split(separator: ":").compactMap { Int($0) }
        let eve: (Int, Int)? = parts.count == 2 && (0..<24).contains(parts[0]) && (0..<60).contains(parts[1]) ? (parts[0], parts[1]) : nil
        /// Vortag zur Uhrzeit – Wanduhrzeit, auch über die Zeitumstellung hinweg
        func eveOf(_ start: Date) -> Date {
            let day = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: start))!
            return cal.date(bySettingHour: eve!.0, minute: eve!.1, second: 0, of: day)!
        }
        var out: [Reminder] = []
        let reminders = events["appointment_reminder"] != false
        for a in mine {
            let start = a.time("start")!
            let id = a.int("id")
            if minutesBefore > 0 && reminders {
                out.append(Reminder(tag: tag(id, start, "v"), at: start.addingTimeInterval(-Double(minutesBefore) * 60), until: start,
                    title: "Gleich: \(a.str("subject"))",
                    body: [Fmt.range(start, a.time("end")), a.str("customer_name"), a.str("location")].filter { !$0.isEmpty }.joined(separator: "\n"),
                    url: customer ? "/portal/termine" : "/termine/\(id)"))
            }
            if customer && eve != nil && reminders {
                out.append(Reminder(tag: tag(id, start, "t"), at: eveOf(start), until: cal.startOfDay(for: start), title: "Morgen: \(a.str("subject"))",
                    body: Fmt.range(start, a.time("end")), url: "/portal/termine"))
            }
        }
        if !customer && eve != nil && events["appointment_digest"] != false {
            let days = Dictionary(grouping: mine) { cal.startOfDay(for: $0.time("start")!) }
            for (day, list) in days {
                let sorted = list.sorted { $0.time("start")! < $1.time("start")! }
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.timeZone = .current
                f.dateFormat = "yyyy-MM-dd"
                out.append(Reminder(tag: "vortag-\(f.string(from: day))", at: eveOf(sorted[0].time("start")!), until: day,
                    title: list.count == 1 ? "Morgen: 1 Termin" : "Morgen: \(list.count) Termine",
                    body: sorted.map { a in Fmt.time(a.time("start")) + " " + (a.str("customer_name").isEmpty ? "" : a.str("customer_name") + ": ") + a.str("subject") }
                        .joined(separator: "\n"),
                    url: "/termine"))
            }
        }
        return out.sorted { $0.at < $1.at }
    }
}
