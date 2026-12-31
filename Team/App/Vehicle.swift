import SwiftUI
import CsKit

/*
 Dienstwagen oben auf „Einsatz“ wie im Webportal und in cs.ERP (Android): Draufsicht des Modells (GET /api/v1/app/fahrzeug → bild,
 Formen aus absoluten M/L/C/Z-Pfaden), Ladestand als Füllung der Dachfläche, beim Laden Strom im Kabel und pulsierende
 Ladeklappe, bei Klimatisierung Luftströme im Innenraum. Modelle ohne Bild: nur die Werte.
 */

private struct CarShape {
    let path: Path
    let fill: Character
    let stroke: CGFloat
    let role: String
}

private struct CarImage {
    let shapes: [CarShape]
    let port: CGPoint
    let roof: CGRect

    init?(_ j: JSON) {
        shapes = j.list("shapes").map { CarShape(path: svgPath($0.str("d")), fill: $0.str("f").first ?? "n",
                                                 stroke: CGFloat($0.dbl("s") ?? 0), role: $0.str("r")) }
        guard !shapes.isEmpty, let r = j.obj("roof") else { return nil }
        var p = CGPoint.zero
        if case .array(let a) = j["port"], a.count == 2, case .number(let x) = a[0], case .number(let y) = a[1] { p = CGPoint(x: x, y: y) }
        port = p
        roof = CGRect(x: r.dbl("x") ?? 0, y: r.dbl("y") ?? 0, width: r.dbl("w") ?? 0, height: r.dbl("h") ?? 0)
    }
}

/// Nur absolute M, L, C, Z – mehr erzeugt bin/fahrzeugbilder nicht.
private func svgPath(_ d: String) -> Path {
    var p = Path()
    var tokens: [String] = []
    var cur = ""
    for ch in d {
        if "MLCZ".contains(ch) { if !cur.isEmpty { tokens.append(cur); cur = "" }; tokens.append(String(ch)) }
        else if ch == " " || ch == "," { if !cur.isEmpty { tokens.append(cur); cur = "" } }
        else if ch == "-" && !cur.isEmpty { tokens.append(cur); cur = "-" }
        else { cur.append(ch) }
    }
    if !cur.isEmpty { tokens.append(cur) }
    var i = 0
    var cmd: Character = "M"
    func n() -> CGFloat { defer { i += 1 }; return i < tokens.count ? CGFloat(Double(tokens[i]) ?? 0) : 0 }
    func pt() -> CGPoint { let x = n(); return CGPoint(x: x, y: n()) }
    while i < tokens.count {
        if let c = tokens[i].first, c.isLetter {
            cmd = c; i += 1
            if cmd == "Z" { p.closeSubpath(); continue }
        }
        switch cmd {
        case "M": p.move(to: pt()); cmd = "L"
        case "L": p.addLine(to: pt())
        case "C": let c1 = pt(), c2 = pt(); p.addCurve(to: pt(), control1: c1, control2: c2)
        default: i += 1
        }
    }
    return p
}

private let vbX: CGFloat = -170, vbW: CGFloat = 970, vbH: CGFloat = 440
private let yellow = Color(red: 1, green: 0.83, blue: 0.23)

struct VehicleCard: View {
    @State private var r = Remote("/api/v1/app/fahrzeug")
    @State private var busy = false
    @Environment(Repo.self) private var repo

    var body: some View {
        Group {
            if let d = r.data { card(d) }
        }
        .task(id: repo.version) { await r.load() }
    }

    @ViewBuilder private func card(_ d: JSON) -> some View {
        let s = d.obj("status")
        let soc = s?.dbl("soc")
        let charging = s?.bool("laedt") ?? false
        let plugged = charging || (s?.bool("eingesteckt") ?? false)
        let climate = s?.bool("klima") ?? false
        let heat = s?.dbl("aussen_c").map { $0 < 18 } ?? true
        let f = s?.obj("funktionen")
        let color: Color = soc.map { $0 < 20 ? .red : $0 < 50 ? .orange : .green } ?? .secondary
        VStack(alignment: .leading, spacing: 8) {
            Label([d.str("marke"), d.str("modell"), s?.str("kennzeichen") ?? ""].filter { !$0.isEmpty }.joined(separator: " · "), systemImage: "car.fill")
                .font(.subheadline).foregroundStyle(.secondary)
            if let bild = d.obj("bild"), let img = CarImage(bild) {
                CarCanvas(img: img, soc: soc, socColor: color, charging: charging, plugged: plugged, climate: climate, heat: heat)
            }
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(soc.map { "\(Int($0.rounded())) %" } ?? "– %").font(.title2.weight(.semibold)).foregroundStyle(color)
                if let km = s?.dbl("reichweite_km") { Muted("\(Int(km.rounded())) km") }
                if charging {
                    Muted((["lädt", s?.dbl("ladeleistung_kw").map { String(format: "%.1f kW", $0) },
                            s.flatMap { $0.int("restzeit_min") > 0 ? String(format: "noch %d:%02d h", $0.int("restzeit_min") / 60, $0.int("restzeit_min") % 60) : nil }]
                        as [String?]).compactMap { $0 }.joined(separator: " · "))
                } else if plugged { Muted("eingesteckt") }
                if climate { Muted("Klima läuft") }
            }
            let err = d.str("error_text").isEmpty ? (s?.str("fehler") ?? "") : d.str("error_text")
            if !err.isEmpty { Text(err).font(.footnote).foregroundStyle(.red) }
            HStack {
                if f?.bool("klima") == true {
                    BusyButton(title: climate ? "Klima aus" : "Klimatisieren", icon: "fan", busy: busy, prominent: !climate) {
                        act(climate ? "klima_stopp" : "klima_start")
                    }
                }
                if f?.bool("laden") == true && plugged {
                    BusyButton(title: charging ? "Laden beenden" : "Laden starten", icon: "bolt.fill", busy: busy, prominent: !charging) {
                        act(charging ? "laden_stopp" : "laden_start")
                    }
                }
                Spacer()
                Button { perform($busy) { r.json = try await repo.direct("GET", "/api/v1/app/fahrzeug?aktualisieren=1") } } label: {
                    Image(systemName: "arrow.clockwise")
                }.accessibilityLabel("Aktualisieren").disabled(busy)
            }
        }
        .padding(.vertical, 4)
    }

    private func act(_ typ: String) {
        perform($busy) {
            let res = try await repo.direct("POST", "/api/v1/app/fahrzeug/aktion", body: ["typ": .string(typ)])
            say(res.obj("data")?.str("message") ?? "Auftrag gesendet.")
            try await Task.sleep(for: .seconds(70))         // das Auto meldet den neuen Stand nach ein bis zwei Minuten
            r.json = try await repo.direct("GET", "/api/v1/app/fahrzeug?aktualisieren=1")
        }
    }
}

private struct CarCanvas: View {
    let img: CarImage
    let soc: Double?
    let socColor: Color
    let charging: Bool
    let plugged: Bool
    let climate: Bool
    let heat: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TimelineView(.animation(paused: still || !(charging || climate))) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in draw(&ctx, size, t: still ? 0.5 : t) }
        }
        .aspectRatio(vbW / vbH, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Fahrzeug" + (soc.map { ", Ladestand \(Int($0.rounded())) %" } ?? "") + (charging ? ", lädt" : "") + (climate ? ", Klimatisierung läuft" : ""))
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize, t: TimeInterval) {
        let k = size.width / vbW
        ctx.scaleBy(x: k, y: k)
        ctx.translateBy(x: -vbX, y: 0)
        let line: Color = scheme == .dark ? Color(white: 0.92) : Color(white: 0.09)
        let card: Color = scheme == .dark ? Color(white: 0.11) : .white
        let tint = scheme == .dark ? Color(red: 0.10, green: 0.16, blue: 0.22) : Color(red: 0.87, green: 0.93, blue: 0.99)
        let glass = scheme == .dark ? Color(red: 0.75, green: 0.83, blue: 0.92) : Color(red: 0.16, green: 0.22, blue: 0.30)
        let flow = t.truncatingRemainder(dividingBy: 0.9) / 0.9
        let air = t.truncatingRemainder(dividingBy: 2.2) / 2.2
        let glow = 0.775 + 0.225 * cos(t * .pi / 0.8)
        let round = StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round)

        if plugged {
            ctx.fill(Path(roundedRect: CGRect(x: -160, y: 150, width: 56, height: 140), cornerRadius: 9), with: .color(line.opacity(0.5)))
            ctx.fill(Path(roundedRect: CGRect(x: -150, y: 162, width: 36, height: 26), cornerRadius: 3), with: .color(Color(red: 0.5, green: 0.82, blue: 1)))
            var cable = Path()
            cable.move(to: CGPoint(x: -104, y: 250))
            cable.addCurve(to: img.port, control1: CGPoint(x: -40, y: 250), control2: CGPoint(x: img.port.x - 90, y: img.port.y))
            ctx.stroke(cable, with: .color(line.opacity(0.7)), style: StrokeStyle(lineWidth: 9, lineCap: .round))
            if charging {
                ctx.stroke(cable, with: .color(yellow), style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [8, 18], dashPhase: -26 * flow))
            }
        }
        for sh in img.shapes {
            let fill: Color? = switch sh.fill {
            case "l": sh.role == "body" ? tint : card
            case "d": sh.role == "glass" ? glass : line
            default: nil
            }
            if let fill { ctx.fill(sh.path, with: .color(fill)) }
            if sh.stroke > 0 {
                var st = round
                st.lineWidth = sh.stroke
                ctx.stroke(sh.path, with: .color(line), style: st)
            }
            if sh.role == "roof", let soc {
                var c = ctx
                c.clip(to: sh.path)
                let w = img.roof.width * min(100, max(1, soc)) / 100
                c.fill(Path(CGRect(x: img.roof.minX, y: img.roof.minY, width: w, height: img.roof.height)),
                       with: .color(socColor.opacity(0.85 * (charging ? glow : 1))))
            }
        }
        if climate {
            let col = heat ? Color(red: 1, green: 0.42, blue: 0.42) : Color(red: 0.3, green: 0.67, blue: 0.97)
            for (i, o) in [-0.28, 0, 0.28].enumerated() {
                let ph = (air + Double(i) * 0.15).truncatingRemainder(dividingBy: 1)
                let alpha = (ph < 0.35 ? ph / 0.35 : (1 - ph) / 0.65) * 0.9
                let x = img.roof.minX + 18 - 20 + 170 * ph
                let y = img.roof.midY + o * img.roof.height
                var wave = Path()
                wave.move(to: CGPoint(x: x, y: y))
                for n in 0..<3 {
                    wave.addQuadCurve(to: CGPoint(x: x + 44 * Double(n + 1), y: y), control: CGPoint(x: x + 44 * Double(n) + 22, y: n % 2 == 0 ? y - 14 : y + 14))
                }
                ctx.stroke(wave, with: .color(col.opacity(alpha)), style: StrokeStyle(lineWidth: 7, lineCap: .round))
            }
        }
        if charging {
            let rad = 13 * (0.6 + 1.6 * flow)
            ctx.fill(Path(ellipseIn: CGRect(x: img.port.x - rad, y: img.port.y - rad, width: 2 * rad, height: 2 * rad)), with: .color(yellow.opacity(0.9 * (1 - flow))))
        } else if plugged {
            ctx.fill(Path(ellipseIn: CGRect(x: img.port.x - 13, y: img.port.y - 13, width: 26, height: 26)), with: .color(yellow.opacity(0.5)))
        }
    }
}
