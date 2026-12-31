import SwiftUI
import MapKit
import CsKit

/**
 Anfahrt des Technikers für den Kunden: Karte, Restfahrtzeit und Stand. Nur solange cs.ERP die Freigabe gibt (bis zum
 Einchecken). Die Positionen werden nur angezeigt, nie auf dem Gerät gespeichert; abgefragt wird nur, solange die Ansicht offen ist.
 */
struct PortalLiveScreen: View {
    let id: Int
    @Environment(Repo.self) private var repo
    @Environment(\.scenePhase) private var phase
    @State private var appointments = Remote("/api/v1/portal/termine")
    @State private var live: JSON?
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        let appointment = appointments.rows.first { $0.rowId == id }
        Page("Anfahrt live", [appointments]) {
            if let error { Notice(text: error, icon: "wifi.exclamationmark", color: .orange) }
            if !loaded && live == nil { Muted("Standort wird abgefragt …") }
            if let l = live, l.bool("active") {
                LiveStatus(l: l)
                if l.obj("position") != nil || l.obj("target") != nil {
                    LiveMap(l: l)
                        .frame(height: 320)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .listRowInsets(EdgeInsets())
                        .accessibilityLabel("Karte mit Standort der Technik")
                }
            } else if let l = live {
                switch l.str("reason") {
                case "arrived": Notice(text: "Ihr:e Techniker:in ist angekommen.", icon: "checkmark.circle", color: .green)
                case "not_yet": Notice(text: "Die Anfahrt lässt sich ab \(Fmt.time(l.time("from"))) Uhr verfolgen.", icon: "clock")
                default: Notice(text: "Für diesen Termin gibt es keine Live-Anfahrt.", icon: "info.circle")
                }
            }
            if let a = appointment {
                Section {
                    let start = a.time("start")
                    Text(start.map { Fmt.day($0) + ", " + Fmt.range($0, a.time("end")) } ?? "").font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
                    Text(a.str("subject")).font(.headline)
                    Muted(a.str("location"))
                }
            }
            Section {
                Muted("Der Standort ist nur auf dem Weg zu Ihnen sichtbar, bis zum Einchecken bei Ihnen. Ziel ist die Anschrift des Termins – Ihr eigener Standort wird nicht verwendet.")
            }
        }
        // Nur abfragen, solange die Ansicht sichtbar und die App im Vordergrund ist
        .task(id: phase == .active) {
            guard phase == .active else { return }
            await poll()
        }
    }

    private func poll() async {
        while !Task.isCancelled {
            do {
                live = try await repo.direct("GET", "/api/v1/portal/termine/\(id)/standort").obj("data")
                error = nil
            } catch let e as Offline {
                error = e.message
            } catch is CancellationError {
                return
            } catch {
                live = nil
                self.error = error.localizedDescription
            }
            loaded = true
            if let l = live, !l.bool("active"), l.str("reason") != "not_yet" {
                repo.touched()                                              // angekommen: Termine neu laden
                return
            }
            let wait: UInt64 = live?.bool("active") == true ? 15 : 60
            try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
        }
    }
}

private struct LiveStatus: View {
    let l: JSON
    var body: some View {
        let name = l.str("technician").isEmpty ? "Ihr:e Techniker:in" : l.str("technician")
        let position = l.obj("position")
        let eta = l.obj("eta")
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Image(systemName: "car.fill").font(.title).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading) {
                    if position == nil {
                        Text("\(name) ist noch nicht unterwegs").font(.headline)
                    } else if let eta {
                        Text(LiveText.duration(eta.int("seconds"))).font(.title.weight(.semibold))
                        Muted((["Ankunft gegen \(Fmt.time(eta.time("arrival"))) Uhr"] + [eta.dbl("km").map { LiveText.km($0) }].compactMap { $0 }).joined(separator: " · "))
                    } else {
                        Text("\(name) ist unterwegs").font(.headline)
                    }
                }
            }
            if position != nil, let eta { Muted("\(name) ist unterwegs zu Ihnen" + (eta.str("source") == "air" ? " (geschätzt nach Entfernung)" : "")) }
            if let position, l.bool("stale") {
                Text("Seit \(Fmt.time(position.time("at"))) Uhr keine neue Position – vermutlich kein Empfang.").font(.footnote).foregroundStyle(.orange)
            } else if let position {
                Muted("Stand \(Fmt.time(position.time("at"))) Uhr")
            } else {
                Muted("Sobald die Anfahrt beginnt, erscheint sie hier.")
            }
        }
        .padding(.vertical, 4)
    }
}

/// Apple Karten; folgt Techniker und Ziel, kein Verschieben nötig.
struct LiveMap: UIViewRepresentable {
    let l: JSON

    final class Coordinator: NSObject, MKMapViewDelegate {
        let tech = MKPointAnnotation()
        let target = MKPointAnnotation()
        var fitted: [Double] = []

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            let v = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: nil)
            if annotation === tech {
                v.glyphImage = UIImage(systemName: "car.fill")
                v.markerTintColor = UIColor(named: "AccentColor") ?? .systemBlue
                v.displayPriority = .required
            } else {
                v.glyphImage = UIImage(systemName: "house.fill")
                v.markerTintColor = .systemGreen
            }
            return v
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.isScrollEnabled = false
        map.isZoomEnabled = false
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsCompass = false
        map.pointOfInterestFilter = .excludingAll
        map.cameraZoomRange = MKMapView.CameraZoomRange(minCenterCoordinateDistance: 400)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let c = context.coordinator
        var points: [CLLocationCoordinate2D] = []
        for (json, pin, title) in [(l.obj("position"), c.tech, "Techniker:in"), (l.obj("target"), c.target, "Ziel")] {
            if let p = json, let lat = p.dbl("lat"), let lng = p.dbl("lng") {
                let coord = CLLocationCoordinate2D(latitude: lat, longitude: lng)
                pin.coordinate = coord
                pin.title = title
                points.append(coord)
                if !map.annotations.contains(where: { $0 === pin }) { map.addAnnotation(pin) }
            } else if map.annotations.contains(where: { $0 === pin }) {
                map.removeAnnotation(pin)
            }
        }
        let key = points.flatMap { [$0.latitude, $0.longitude] }
        guard !points.isEmpty, key != c.fitted else { return }
        let animate = !c.fitted.isEmpty
        c.fitted = key
        if points.count == 1 {
            map.setRegion(MKCoordinateRegion(center: points[0], latitudinalMeters: 1500, longitudinalMeters: 1500), animated: animate)
        } else {
            let rect = points.map { MKMapRect(origin: MKMapPoint($0), size: MKMapSize(width: 1, height: 1)) }.reduce(MKMapRect.null) { $0.union($1) }
            map.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 50, left: 40, bottom: 40, right: 40), animated: animate)
        }
    }
}
