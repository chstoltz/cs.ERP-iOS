import Foundation
import CoreLocation
import UIKit
@preconcurrency import UserNotifications
import CsKit

/// Ein- und Auschecken über die Warteschlange.
extension Repo {
    func checkIn(_ id: Int, title: String, at: Date, lat: Double?, lng: Double?, accuracy: Double?, auto: Bool) async -> Sent {
        let r = await send("POST", "/api/v1/termine/\(id)/einchecken", body: json(("at", .string(Time.iso(at))), ("lat", lat.json), ("lng", lng.json),
            ("accuracy", accuracy.json), ("source", .string(auto ? "geofence" : "manual"))), title: "Einchecken: \(title)", ref: "checkin:\(id)")
        Background.replan()
        return r
    }

    /// Auschecken; mit `report` entsteht der Leistungsnachweis, `signature` = Unterschrift als PNG (Base64) oder nil.
    func checkOut(_ id: Int, title: String, at: Date, notes: String, lat: Double?, lng: Double?,
                  signature: String? = nil, signer: String = "", report: Bool = false) async -> Sent {
        var body = json(("at", .string(Time.iso(at))), ("notes", .string(notes)), ("lat", lat.json), ("lng", lng.json))
        if let signature { body["signature"] = .string(signature) }
        if !signer.isEmpty { body["signer"] = .string(signer) }
        if report { body["report"] = .bool(true) }
        let r = await send("POST", "/api/v1/termine/\(id)/auschecken", body: body, title: "Auschecken: \(title)", ref: "checkout:\(id)")
        Background.replan()
        return r
    }

    /// Automatisches Einchecken zurücknehmen; die Rücknahme geht immer hinterher (eine abgebrochene Übertragung kann angekommen sein).
    func undoCheckIn(_ id: Int) async -> Sent {
        db.markShown("kein-auto-\(id)")                                     // nicht noch einmal automatisch
        return await send("POST", "/api/v1/termine/\(id)/einchecken/zuruecknehmen", body: [:], title: "Einchecken zurücknehmen", ref: "undo:\(id)")
    }
}

/// Mitteilungen rund um den Einsatz und ihre Knöpfe (auch auf der Apple Watch).
extension Notifier {
    static let visit = "EINSATZ"
    static let leftCategory = "VERLASSEN"
    static let undo = "RUECKGAENGIG"
    static let checkOut = "AUSCHECKEN"
    /// Auschecken direkt aus der Mitteilung, mit Notiz (auf der Apple Watch per Diktat)
    static let checkOutNote = "AUSCHECKEN_NOTIZ"
    /// Kategorien der Pushes von cs.ERP (category = Ereignis); die Knöpfe erscheinen auch auf der Apple Watch
    static let reminderCategory = "appointment_reminder"
    static let departureCategory = "appointment_departure"
    static let checkIn = "EINCHECKEN"
    static let route = "ROUTE"
    static let late15 = "VERSPAETUNG_15"

    static var visitCategories: Set<UNNotificationCategory> {
        [
            UNNotificationCategory(identifier: visit, actions: [UNNotificationAction(identifier: undo, title: "Rückgängig", options: [.destructive])], intentIdentifiers: []),
            UNNotificationCategory(identifier: leftCategory, actions: [
                UNTextInputNotificationAction(identifier: checkOutNote, title: "Auschecken", options: [], textInputButtonTitle: "Auschecken",
                                              textInputPlaceholder: "Was wurde erledigt?"),
                UNNotificationAction(identifier: checkOut, title: "In der App öffnen", options: [.foreground]),
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: reminderCategory, actions: [
                UNNotificationAction(identifier: checkIn, title: "Einchecken", options: [], icon: UNNotificationActionIcon(systemImageName: "play.fill")),
                UNNotificationAction(identifier: late15, title: "Ich verspäte mich (15 Min.)", options: [], icon: UNNotificationActionIcon(systemImageName: "hourglass")),
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: departureCategory, actions: [
                UNNotificationAction(identifier: route, title: "Route", options: [.foreground], icon: UNNotificationActionIcon(systemImageName: "car.fill")),
                UNNotificationAction(identifier: late15, title: "Ich verspäte mich (15 Min.)", options: [], icon: UNNotificationActionIcon(systemImageName: "hourglass")),
            ], intentIdentifiers: []),
        ]
    }

    private static func visitNote(_ id: String, title: String, body: String, url: String, category: String?, appointment: Int, extra: [String: Any] = [:]) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        c.userInfo = extra.merging(["url": url, "id": appointment]) { a, _ in a }
        c.interruptionLevel = .timeSensitive
        if let category { c.categoryIdentifier = category }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    static func checkedIn(_ id: Int, title: String, time: String, distance: Int?, offline: Bool) {
        let where_ = distance.map { "\nCa. \($0) m vom Terminort." } ?? ""
        visitNote("einsatz-\(id)", title: "Eingecheckt um \(time)", body: title + where_ + (offline ? "\nWird übertragen, sobald wieder Netz da ist." : ""),
                  url: "/termine/\(id)", category: visit, appointment: id)
    }

    static func checkInFailed(_ id: Int, title: String, reason: String) {
        visitNote("einsatz-\(id)", title: "Nicht automatisch eingecheckt", body: "\(title): \(reason)", url: "/termine/\(id)", category: nil, appointment: id)
    }

    /// `at`: seit dann außerhalb – Zeitpunkt fürs Auschecken aus der Mitteilung
    static func left(_ id: Int, title: String, at: Date) {
        visitNote("verlassen-\(id)", title: "Noch eingecheckt", body: "\(title): Sie haben den Einsatzort um \(Fmt.time(at)) verlassen. Auschecken?",
                  url: "/termine/\(id)?auschecken", category: leftCategory, appointment: id, extra: ["left_at": Time.iso(at)])
    }
}

/// Standort: nur mit Freigabe, nur für eigene Termine (Einchecken, Live-Anfahrt).
@MainActor
final class Location: NSObject, CLLocationManagerDelegate {
    static let shared = Location()
    private let manager = CLLocationManager()
    private var waiting: [CheckedContinuation<CLLocation?, Never>] = []

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    /// Hintergrund-Standort erlaubt (Geofencing, Live-Anfahrt)
    static var mayWatch: Bool { shared.manager.authorizationStatus == .authorizedAlways }
    static var mayLocate: Bool { [.authorizedAlways, .authorizedWhenInUse].contains(shared.manager.authorizationStatus) }

    func askAlways() {
        switch manager.authorizationStatus {
        case .notDetermined, .authorizedWhenInUse: manager.requestAlwaysAuthorization()
        case .denied, .restricted: Open.url(UIApplication.openSettingsURLString)
        default: break
        }
    }

    /// Aktuelle Position für Ein-/Auschecken; ohne Freigabe oder nach 8 Sekunden ohne Fix: nil.
    static func current() async -> CLLocation? {
        guard mayLocate else { return nil }
        if let last = shared.manager.location, last.timestamp.timeIntervalSinceNow > -60, last.horizontalAccuracy < 100 { return last }
        return await withCheckedContinuation { c in
            shared.waiting.append(c)
            if shared.waiting.count == 1 { shared.manager.requestLocation() }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                shared.finish(shared.manager.location)
            }
        }
    }

    private func finish(_ l: CLLocation?) {
        let w = waiting
        waiting = []
        w.forEach { $0.resume(returning: l) }
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.stopMonitoringSignificantLocationChanges()
        for r in manager.monitoredRegions { manager.stopMonitoring(for: r) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let l = locations.last
        Task { @MainActor in self.finish(l) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(nil) }
    }
}
