import Foundation

/// Zeitpunkte der Schnittstelle: ISO 8601 mit Zeitzone („2026-12-14T10:00:00+01:00“).
public enum Time {
    private static func formatter() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }

    public static func parse(_ value: String) -> Date? {
        let v = value.trimmingCharacters(in: .whitespaces)
        guard !v.isEmpty else { return nil }
        if let d = formatter().date(from: v) { return d }
        let f = formatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: v)
    }

    /// Mit Offset der Ortszeit, ohne Sekundenbruchteile – wie die Android-App (`Repo.iso`).
    public static func iso(_ date: Date, zone: TimeZone = .current) -> String {
        let f = formatter()
        f.timeZone = zone
        return f.string(from: Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)))
    }

    public static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        c.locale = Locale(identifier: "de_DE")
        return c
    }
}

/// Anzeigeformate wie in cs.ERP (deutsch).
public enum Fmt {
    private static let de = Locale(identifier: "de_DE")

    private static func pattern(_ p: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = de
        f.timeZone = .current
        f.dateFormat = p
        return f
    }

    public static func time(_ d: Date?) -> String { d.map { pattern("HH:mm").string(from: $0) } ?? "" }
    public static func date(_ d: Date?) -> String { d.map { pattern("dd.MM.yyyy").string(from: $0) } ?? "" }

    /// „2026-12-14“ → „14.12.2026“; anderes bleibt, wie es ist.
    public static func isoDate(_ value: String) -> String {
        let f = pattern("yyyy-MM-dd")
        guard value.count >= 10, let d = f.date(from: String(value.prefix(10))) else { return value }
        return pattern("dd.MM.yyyy").string(from: d)
    }

    /// Heute, Morgen, Gestern oder „Mi., 16. Dezember“ (mit Jahr, wenn nicht dieses)
    public static func day(_ d: Date, today: Date = Date()) -> String {
        let c = Time.calendar
        let days = c.dateComponents([.day], from: c.startOfDay(for: today), to: c.startOfDay(for: d)).day ?? 0
        switch days {
        case 0: return "Heute"
        case 1: return "Morgen"
        case -1: return "Gestern"
        default:
            let text = pattern("EEE, d. MMMM").string(from: d)
            return c.component(.year, from: d) == c.component(.year, from: today) ? text : "\(text) \(c.component(.year, from: d))"
        }
    }

    public static func range(_ start: Date?, _ end: Date?) -> String {
        guard let start else { return "" }
        guard let end, end > start else { return time(start) + " Uhr" }
        return "\(time(start)) – \(time(end)) Uhr"
    }

    /// „10:42“ heute, sonst „13.12. 10:42“, in anderen Jahren mit Jahr.
    public static func stamp(_ d: Date?, today: Date = Date()) -> String {
        guard let d else { return "" }
        let c = Time.calendar
        if c.isDate(d, inSameDayAs: today) { return time(d) }
        if c.component(.year, from: d) == c.component(.year, from: today) { return pattern("dd.MM.").string(from: d) + " " + time(d) }
        return date(d) + " " + time(d)
    }

    /// „15 Min.“, „1 Std.“, „1 Std. 30 Min.“
    public static func minutes(_ m: Int) -> String {
        if m < 60 { return "\(m) Min." }
        return m % 60 == 0 ? "\(m / 60) Std." : "\(m / 60) Std. \(m % 60) Min."
    }

    public static func money(_ cents: Int) -> String {
        let f = NumberFormatter()
        f.locale = de
        f.numberStyle = .currency
        f.currencyCode = "EUR"
        return f.string(from: NSNumber(value: Double(cents) / 100)) ?? "\(cents / 100) €"
    }

    public static func size(_ bytes: Int) -> String {
        if bytes >= 1_000_000 { return String(format: "%.1f MB", Double(bytes) / 1_000_000).replacingOccurrences(of: ".", with: ",") }
        if bytes >= 1_000 { return "\(bytes / 1_000) kB" }
        return "\(bytes) B"
    }
}

/// Beschriftungen der Zustände (wie cs.ERP)
public enum Labels {
    public static func ticket(_ s: String) -> String {
        ["open": "Offen", "pending": "Wartet auf Rückmeldung", "closed": "Erledigt"][s] ?? s
    }

    public static func priority(_ p: String) -> String {
        ["low": "Niedrig", "high": "Hoch"][p] ?? "Normal"
    }

    public static func appointment(_ s: String) -> String {
        ["requested": "Angefragt", "confirmed": "Bestätigt", "declined": "Abgelehnt", "cancelled": "Abgesagt", "done": "Erledigt"][s] ?? s
    }

    public static func document(_ t: String) -> String {
        ["quote": "Angebot", "order": "Auftrag", "invoice": "Rechnung", "reminder": "Mahnung", "credit": "Gutschrift"][t] ?? t
    }

    public static func documentStatus(_ s: String) -> String {
        ["draft": "Entwurf", "open": "Offen", "accepted": "Angenommen", "declined": "Abgelehnt", "done": "Erledigt", "partial": "Teilweise bezahlt",
         "paid": "Bezahlt", "cancelled": "Storniert", "storno": "Storniert"][s] ?? s
    }
}

/// Texte der Live-Anfahrt
public enum LiveText {
    public static func duration(_ seconds: Int) -> String {
        let m = max(1, (seconds + 59) / 60)
        if seconds < 90 { return "Gleich da" }
        if m < 60 { return "ca. \(m) Min." }
        return "ca. \(m / 60) Std. \(m % 60) Min."
    }

    public static func km(_ km: Double) -> String {
        if km < 1 { return "\(Int((km * 1000).rounded()) / 50 * 50) m" }
        return String(format: "%.1f km", km).replacingOccurrences(of: ".", with: ",")
    }
}
