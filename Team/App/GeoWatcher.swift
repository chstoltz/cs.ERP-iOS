import Foundation
import CoreLocation
import CsKit

/**
 Prüft rund um eigene Termine, ob der Einsatzort erreicht ist, und checkt dann ein (wie `GeoService` in cs.ERP (Android)). Läuft nur im
 Zeitfenster eines Termins und nur, wenn der Mitarbeiter es eingeschaltet hat. Positionen bleiben auf dem Gerät – übertragen wird
 nur die eine beim Einchecken.

 Live-Standort (wenn in cs.ERP eingeschaltet): auf dem Weg zu eigenen Vor-Ort-Terminen geht die aktuelle Position ab x Minuten
 vor Beginn bis zum Einchecken an cs.ERP. Direkt gesendet, nie vorgemerkt: eine alte Position nützt niemandem.

 Sparsam: iOS weckt die App über überwachte Bereiche (3 km um anstehende Terminorte, der Umkreis um den Terminort) und
 über deutliche Ortswechsel. Laufend geortet wird nur in der Nähe eines Termins, für die Live-Anfahrt und nach dem Verlassen
 des Einsatzorts für höchstens 5 Minuten zur Bestätigung – nicht während des ganzen Einsatzes.
 */
@MainActor
final class GeoWatcher: NSObject, CLLocationManagerDelegate {
    static let shared = GeoWatcher()

    private let manager = CLLocationManager()
    private var arrivals: [Int: ArrivalDetector] = [:]
    private var leaves: [Int: LeaveDetector] = [:]
    private var targets: [GeoTarget] = []
    private var tracks: [TrackTarget] = []
    private var last: CLLocation?
    private var sentAt = Date.distantPast
    private var sentFrom: CLLocation?
    private var paused: [Int: Date] = [:]
    private var running = false
    private var busy = false
    private var timer: Timer?
    private var activity: CLBackgroundActivitySession?
    private var accuracyLevel = 0.0
    /// Nach dem Verlassen des Bereichs um einen laufenden Einsatz: bis dann genau orten
    private var confirmUntil: Date?

    /// Termine, für die der Server keinen Live-Standort mehr annimmt, so lange
    private static let pause: TimeInterval = 5 * 60

    override init() {
        super.init()
        manager.delegate = self
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .automotiveNavigation
    }

    // MARK: Was zu prüfen ist

    private var repo: Repo { Repo.shared }

    /// Automatisches Einchecken: vom Mitarbeiter eingeschaltet.
    static func geofencing(_ s: Session) -> Bool { s.geofence != nil && Repo.shared.store.geofence && Location.mayWatch }

    /// Live-Standort: von der Firma in cs.ERP eingeschaltet; ohne „Immer“ geht es nicht.
    static func tracking(_ s: Session) -> Bool { s.tracking != nil && Location.mayWatch }

    static func enabled(_ s: Session) -> Bool { geofencing(s) || tracking(s) }

    private func assignments() -> [JSON] {
        (repo.cached("/api/v1/einsatz")?.0.list("data") ?? []).map { repo.overlay($0) }
    }

    func allTargets(_ s: Session) -> [GeoTarget] {
        guard Self.geofencing(s) else { return [] }
        return Geo.targets(assignments(), beforeMinutes: s.geofence?.int("before_minutes", 60) ?? 60) { repo.db.wasShown("kein-auto-\($0)") }
    }

    func allTracks(_ s: Session) -> [TrackTarget] {
        guard Self.tracking(s) else { return [] }
        let now = Date()
        // Überlagert: noch nicht übertragenes Einchecken beendet das Senden sofort
        return Geo.tracks(assignments(), beforeMinutes: s.tracking?.int("minutes_before", 15) ?? 15) { (paused[$0] ?? .distantPast) > now }
    }

    private var radius: Double { repo.session?.geofence?.dbl("radius") ?? 150 }
    /// Bereich, bei dessen Betreten iOS die App weckt, damit sie rechtzeitig genau ortet
    private var near: Double { min(3_000, manager.maximumRegionMonitoringDistance) }
    private var dwell: TimeInterval { Double(repo.session?.geofence?.int("dwell_minutes", 2) ?? 2) * 60 }

    // MARK: Planen

    /// Bereiche überwachen und bei Bedarf die laufende Prüfung starten oder beenden.
    func replan() {
        guard let s = repo.session, Self.enabled(s) else { return stopAll() }
        let now = Date()
        let targets = allTargets(s)
        let tracks = allTracks(s)
        // Bereiche um die nächsten Terminorte (Betreten weckt zum Einchecken, Verlassen bei laufendem Einsatz zum Auschecken)
        // und 3 km darum für Termine im Zeitfenster (dann beginnt die genaue Ortung); höchstens 20 je App
        let wanted = targets.filter { $0.until > now }.sorted { $0.from < $1.from }.prefix(15)
        var regions: [String: CLCircularRegion] = [:]
        for t in wanted {
            let center = CLLocationCoordinate2D(latitude: t.lat, longitude: t.lng)
            regions["termin-\(t.id)"] = CLCircularRegion(center: center, radius: max(radius, 100), identifier: "termin-\(t.id)")
        }
        for t in wanted where !t.checkedIn && regions.count < 20 {
            let r = CLCircularRegion(center: CLLocationCoordinate2D(latitude: t.lat, longitude: t.lng), radius: near, identifier: "naehe-\(t.id)")
            r.notifyOnExit = false
            regions[r.identifier] = r
        }
        for r in manager.monitoredRegions where regions[r.identifier] == nil { manager.stopMonitoring(for: r) }
        for (id, region) in regions where !manager.monitoredRegions.contains(where: { $0.identifier == id }) { manager.startMonitoring(for: region) }
        // Deutliche Ortswechsel wecken die App unterwegs – so beginnt die Live-Anfahrt auch, wenn die App nicht offen ist
        let today = targets.contains { $0.until > now && $0.from < now.addingTimeInterval(12 * 3600) } || tracks.contains { $0.until > now && $0.from < now.addingTimeInterval(12 * 3600) }
        if today { manager.startMonitoringSignificantLocationChanges() } else { manager.stopMonitoringSignificantLocationChanges() }
        if shouldRun(now, targets: targets.filter { $0.active(now) }, tracks: tracks.filter { $0.active(now) }) { start() } else { stop() }
    }

    /// Laufend orten? Live-Anfahrt; in der Nähe eines Termins, an dem noch nicht eingecheckt ist; beim Bestätigen des Verlassens.
    private func shouldRun(_ now: Date, targets: [GeoTarget], tracks: [TrackTarget]) -> Bool {
        if !tracks.isEmpty { return true }
        if let until = confirmUntil, until > now { return true }
        confirmUntil = nil
        let arriving = targets.filter { !$0.checkedIn }
        guard !arriving.isEmpty, !targets.contains(where: \.checkedIn) else { return false }
        let fresh = last.flatMap { $0.timestamp.timeIntervalSinceNow > -600 ? $0 : nil }
        let distance = fresh.flatMap { p in arriving.map { Geo.distance(p.coordinate.latitude, p.coordinate.longitude, $0.lat, $0.lng) }.min() }
        return Geo.approach(distance: distance, running: running)
    }

    private func start() {
        guard !running else { return }
        running = true
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        activity = CLBackgroundActivitySession()
        accuracyLevel = 0
        manager.startUpdatingLocation()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in Task { @MainActor in await GeoWatcher.shared.tick() } }
        Task { await tick() }
    }

    private func stop() {
        guard running else { return }
        running = false
        timer?.invalidate()
        timer = nil
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        activity?.invalidate()
        activity = nil
    }

    func stopAll() {
        stop()
        manager.stopMonitoringSignificantLocationChanges()
        for r in manager.monitoredRegions { manager.stopMonitoring(for: r) }
        arrivals = [:]
        leaves = [:]
    }

    // MARK: Prüfen

    private func tick() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let now = Date()
        guard let s = repo.session, Self.enabled(s) else { return stopAll() }
        targets = allTargets(s).filter { $0.active(now) }
        tracks = allTracks(s).filter { $0.active(now) }
        if !shouldRun(now, targets: targets, tracks: tracks) {
            stop()
            return
        }
        // Läuft schon ein Einsatz, wird nicht nebenbei ein zweiter begonnen
        if !targets.contains(where: \.checkedIn) {
            for t in targets.filter({ !$0.checkedIn }).sorted(by: { $0.start < $1.start }) {
                if let at = arrivals[t.id]?.arrivedAt(now) { await arrive(t, at); break }
            }
        }
        listen()
        report()
    }

    private func arrive(_ t: GeoTarget, _ at: Date) async {
        arrivals[t.id] = nil
        let p = last
        let distance = p.map { Int(Geo.distance($0.coordinate.latitude, $0.coordinate.longitude, t.lat, t.lng).rounded()) }
        let r = await repo.checkIn(t.id, title: t.title, at: at, lat: p?.coordinate.latitude, lng: p?.coordinate.longitude, accuracy: p?.horizontalAccuracy, auto: true)
        switch r {
        case .rejected(let message, _):
            repo.db.markShown("kein-auto-\(t.id)")
            Notifier.checkInFailed(t.id, title: t.title, reason: message)
        default:
            Notifier.checkedIn(t.id, title: t.title, time: Fmt.time(at), distance: distance, offline: r == .queued)
        }
    }

    /// Genauigkeit nach Entfernung: weit weg grob und sparsam, nah am Ziel genau.
    private func listen() {
        let distance = last.flatMap { p in targets.map { Geo.distance(p.coordinate.latitude, p.coordinate.longitude, $0.lat, $0.lng) }.min() }
        var wanted = Geo.interval(distance: distance, onlyLeaving: !targets.isEmpty && targets.allSatisfy(\.checkedIn))
        if !tracks.isEmpty || confirmUntil != nil { wanted = min(wanted, 10) }
        guard wanted != accuracyLevel else { return }
        accuracyLevel = wanted
        if wanted <= 20 {
            manager.desiredAccuracy = kCLLocationAccuracyBest
            manager.distanceFilter = 10
        } else {
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.distanceFilter = wanted >= 180 ? 500 : 150
        }
    }

    /// Position für den Kunden: nur frische Messungen, höchstens alle 10 bis 30 Sekunden.
    private func report() {
        guard let p = last, !tracks.isEmpty, p.timestamp.timeIntervalSinceNow > -120 else { return }
        let now = Date()
        let moved = sentFrom.map { Geo.distance($0.coordinate.latitude, $0.coordinate.longitude, p.coordinate.latitude, p.coordinate.longitude) }
        guard Geo.sendPosition(sinceLastMs: Int(now.timeIntervalSince(sentAt) * 1000), movedMeters: moved) else { return }
        sentAt = now
        sentFrom = p
        let body = json(("lat", .number(p.coordinate.latitude)), ("lng", .number(p.coordinate.longitude)), ("accuracy", .number(p.horizontalAccuracy)),
                        ("speed", p.speed >= 0 ? .number(p.speed) : nil), ("at", .string(Time.iso(p.timestamp))))
        for t in tracks {
            Task {
                do {
                    let r = try await repo.direct("POST", "/api/v1/termine/\(t.id)/position", body: body).obj("data")
                    // Server winkt ab (eingecheckt, verschoben, abgeschaltet …): eine Weile nicht mehr senden
                    if let r, r.has("active"), !r.bool("active") { paused[t.id] = Date().addingTimeInterval(Self.pause) }
                } catch is ApiError {
                    paused[t.id] = Date().addingTimeInterval(Self.pause)
                } catch {
                    // Funkloch: nächste Position kommt bald
                }
            }
        }
    }

    private func fix(_ location: CLLocation) {
        last = location
        let at = location.timestamp
        for t in targets {
            let distance = Geo.distance(location.coordinate.latitude, location.coordinate.longitude, t.lat, t.lng)
            if t.checkedIn {
                let d = leaves[t.id] ?? LeaveDetector(radius: radius, wasInside: t.auto)
                leaves[t.id] = d
                if d.fix(at: at, distance: distance, accuracy: location.horizontalAccuracy) && repo.db.markShown("verlassen-\(t.id)") {
                    Notifier.left(t.id, title: t.title, at: d.leftAt ?? at)
                    confirmUntil = nil
                }
            } else {
                let d = arrivals[t.id] ?? ArrivalDetector(radius: radius, dwell: dwell)
                arrivals[t.id] = d
                d.fix(at: at, distance: distance, accuracy: location.horizontalAccuracy)
            }
        }
    }

    // MARK: CLLocationManagerDelegate

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            for l in locations { self.fix(l) }
            if !self.running { self.replan() }                                  // von iOS geweckt (deutlicher Ortswechsel)
            if self.running { await self.tick() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        Task { @MainActor in self.replan() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        let id = region.identifier
        Task { @MainActor in self.exited(id) }
    }

    /// Bereich um einen laufenden Einsatz verlassen: einige Minuten genau orten, ob es wirklich so ist.
    private func exited(_ region: String) {
        if region.hasPrefix("termin-"), let id = Int(region.dropFirst(7)), let s = repo.session,
           allTargets(s).contains(where: { $0.id == id && $0.checkedIn }), !repo.db.wasShown("verlassen-\(id)") {
            leaves[id] = LeaveDetector(radius: radius, wasInside: true)
            confirmUntil = Date().addingTimeInterval(Geo.confirmLeave)
            accuracyLevel = 0
        }
        replan()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.replan() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
