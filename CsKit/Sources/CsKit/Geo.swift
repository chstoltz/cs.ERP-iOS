import Foundation

/// Ein eigener Termin, dessen Ort geprüft wird – oder ein laufender Einsatz, dessen Verlassen gemeldet wird.
public struct GeoTarget: Equatable, Sendable {
    public let id: Int
    public let title: String
    public let lat: Double
    public let lng: Double
    public let from: Date
    public let until: Date
    public let checkedIn: Bool
    public let auto: Bool
    public let start: Date

    public func active(_ now: Date) -> Bool { now >= from && now < until }
}

/// Eigener Vor-Ort-Termin, auf dessen Weg der Kunde den Standort sieht (Live-Anfahrt): ab `from` bis zum Einchecken, längstens `until`.
public struct TrackTarget: Equatable, Sendable {
    public let id: Int
    public let title: String
    public let from: Date
    public let until: Date

    public func active(_ now: Date) -> Bool { now >= from && now < until }
}

/// Reine Logik der Ortsprüfung (wie `Geo` in cs.ERP (Android)).
public enum Geo {
    public static func distance(_ lat1: Double, _ lng1: Double, _ lat2: Double, _ lng2: Double) -> Double {
        let dLat = (lat2 - lat1) * .pi / 180
        let dLng = (lng2 - lng1) * .pi / 180
        let a = pow(sin(dLat / 2), 2) + cos(lat1 * .pi / 180) * cos(lat2 * .pi / 180) * pow(sin(dLng / 2), 2)
        return 2 * 6_371_000 * asin(sqrt(a))
    }

    private static func title(_ a: JSON) -> String {
        [a.str("customer_name"), a.str("subject")].filter { !$0.isEmpty }.joined(separator: " – ")
    }

    /// Nur eigene, bestätigte Termine vor Ort mit bekannter Position; ab `beforeMinutes` vor Beginn bis 2 Stunden nach dem geplanten Ende.
    public static func targets(_ appointments: [JSON], beforeMinutes: Int, skip: (Int) -> Bool) -> [GeoTarget] {
        appointments.compactMap { a in
            guard let start = a.time("start"), let lat = a.dbl("lat"), let lng = a.dbl("lng") else { return nil }
            let id = a.int("id")
            guard a.bool("mine"), a.str("status") == "confirmed", a.str("kind") == "onsite", a.str("checkout_at").isEmpty else { return nil }
            let checkin = a.time("checkin_at")
            if checkin == nil && skip(id) { return nil }
            if let checkin {
                return GeoTarget(id: id, title: title(a), lat: lat, lng: lng, from: checkin, until: checkin.addingTimeInterval(12 * 3600), checkedIn: true,
                                 auto: a.str("checkin_source") == "geofence", start: start)
            }
            let end = max(a.time("end") ?? start, start.addingTimeInterval(3600))
            return GeoTarget(id: id, title: title(a), lat: lat, lng: lng, from: start.addingTimeInterval(-Double(beforeMinutes) * 60),
                             until: end.addingTimeInterval(2 * 3600), checkedIn: false, auto: false, start: start)
        }
    }

    /// Termine, für die die App ihre Position schickt (gleiche Regeln wie TrackingService::window im Server). `ended`: Server hat abgewunken.
    public static func tracks(_ appointments: [JSON], beforeMinutes: Int, ended: (Int) -> Bool) -> [TrackTarget] {
        appointments.compactMap { a in
            guard let start = a.time("start") else { return nil }
            let id = a.int("id")
            guard a.bool("mine"), a.str("status") == "confirmed", a.str("kind") == "onsite",
                  !a.str("location").trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            guard a.str("checkin_at").isEmpty, a.str("checkout_at").isEmpty, !ended(id) else { return nil }
            return TrackTarget(id: id, title: title(a), from: start.addingTimeInterval(-Double(beforeMinutes) * 60),
                               until: max(a.time("end") ?? start, start.addingTimeInterval(3600)))
        }
    }

    /// Position erneut senden? Alle 30 Sekunden, bei deutlicher Bewegung schon nach 10.
    public static func sendPosition(sinceLastMs: Int, movedMeters: Double?) -> Bool {
        guard let moved = movedMeters else { return true }
        if sinceLastMs >= 30_000 { return true }
        return sinceLastMs >= 10_000 && moved > 150
    }

    /// Laufend orten, um die Ankunft zu erkennen? Erst ab 3 km Nähe, aus bis 6 km (dazwischen bleibt es, wie es ist); weiter weg weckt
    /// iOS die App bei deutlichen Ortswechseln. Unbekannte Position: orten.
    public static func approach(distance: Double?, running: Bool) -> Bool {
        guard let d = distance else { return true }
        return d <= (running ? 6_000 : 3_000)
    }

    /// Wie lange nach dem Verlassen des Bereichs genau geortet wird, um das Verlassen zu bestätigen.
    public static let confirmLeave: TimeInterval = 5 * 60

    /// Abstand der Messungen in Sekunden: nah am Ziel oft, weit weg selten; nach dem Einchecken nur noch auf Verlassen achten.
    public static func interval(distance: Double?, onlyLeaving: Bool) -> TimeInterval {
        if onlyLeaving { return (distance ?? 0) > 250 ? 30 : 180 }
        guard let d = distance else { return 15 }
        if d > 20_000 { return 180 }
        if d > 5_000 { return 60 }
        if d > 1_000 { return 20 }
        return 10
    }
}

/// Angekommen ist, wer sich `dwell` lang im Umkreis aufhält. Bleibt im Gebäude das GPS-Signal weg, zählt die letzte Position.
public final class ArrivalDetector {
    private let radius: Double
    private let dwell: TimeInterval
    private var insideSince: Date?

    /// Ungenauer als das zählt nicht als „am Ort“ (WLAN-/Funkzellenortung liegt oft Hunderte Meter daneben).
    public static let maxAccuracy = 65.0

    public init(radius: Double, dwell: TimeInterval) { self.radius = radius; self.dwell = dwell }

    public func fix(at: Date, distance: Double, accuracy: Double) {
        if accuracy > max(radius, 100) { return }                                       // zu ungenau
        // Drinnen nur, wenn auch die Messungenauigkeit zur Hälfte noch im Umkreis liegt
        if distance + accuracy / 2 <= radius && accuracy <= min(radius, Self.maxAccuracy) { if insideSince == nil { insideSince = at } }
        else if distance > radius + accuracy { insideSince = nil }                       // sicher draußen; dazwischen nichts ändern
    }

    public func arrivedAt(_ now: Date) -> Date? {
        guard let since = insideSince, now.timeIntervalSince(since) >= dwell else { return nil }
        return since
    }
}

/// Verlassen ist, wer nach dem Einchecken am Ort war und sich zwei Minuten lang deutlich außerhalb aufhält.
public final class LeaveDetector {
    private let radius: Double
    private var wasInside: Bool
    private var outsideSince: Date?
    private var reported = false

    public init(radius: Double, wasInside: Bool) { self.radius = radius; self.wasInside = wasInside }

    /// Seit wann deutlich außerhalb (Zeitpunkt fürs Auschecken)
    public var leftAt: Date? { outsideSince }

    /// true genau einmal
    public func fix(at: Date, distance: Double, accuracy: Double) -> Bool {
        if accuracy > max(radius, 100) { return false }
        if distance <= radius { wasInside = true; outsideSince = nil; return false }
        if distance <= radius + 100 + accuracy { return false }
        let since = outsideSince ?? at
        outsideSince = since
        if !wasInside || reported || at.timeIntervalSince(since) < 120 { return false }
        reported = true
        return true
    }
}

/// Kartenausschnitt aus OpenStreetMap-Kacheln (Web-Mercator, 256 px je Kachel).
public enum MapMath {
    public static let tile = 256

    public static func project(_ lat: Double, _ lng: Double, zoom: Int) -> (x: Double, y: Double) {
        let n = Double(tile) * pow(2, Double(zoom))
        let r = min(max(lat, -85.0511), 85.0511) * .pi / 180
        return ((lng + 180) / 360 * n, (1 - log(tan(r) + 1 / cos(r)) / .pi) / 2 * n)
    }

    public static func fit(_ points: [(Double, Double)], width: Double, height: Double, padding: Double, minZoom: Int = 5, maxZoom: Int = 17) -> Int {
        guard points.count >= 2 else { return min(max(15, minZoom), maxZoom) }
        for z in stride(from: maxZoom, through: minZoom, by: -1) {
            let px = points.map { project($0.0, $0.1, zoom: z) }
            let w = px.map(\.x).max()! - px.map(\.x).min()!
            let h = px.map(\.y).max()! - px.map(\.y).min()!
            if w <= width - 2 * padding && h <= height - 2 * padding { return z }
        }
        return minZoom
    }

    public static func tiles(left: Double, top: Double, width: Double, height: Double, zoom: Int) -> [(x: Int, y: Int)] {
        let n = 1 << zoom
        let x0 = Int(floor(left / Double(tile))), x1 = Int(floor((left + width - 1) / Double(tile)))
        let y0 = max(0, Int(floor(top / Double(tile)))), y1 = min(n - 1, Int(floor((top + height - 1) / Double(tile))))
        guard x0 <= x1, y0 <= y1 else { return [] }
        return (x0...x1).flatMap { x in (y0...y1).map { (x: x, y: $0) } }.filter { $0.x >= 0 && $0.x < n }
    }

    public static func metersPerPixel(lat: Double, zoom: Int) -> Double { 156_543.03392 * cos(lat * .pi / 180) / pow(2, Double(zoom)) }
}
