import SwiftUI
import AVFoundation
import Network
import CsKit

// Bausteine der Tools (Formular in der Seite, Ablaufdiagramm, Ton, Kennwörter); den Aufbau bestimmt cs.ERP: src/Controller/Api/ToolSections.php.
// Gegenstück: ui/Tools.kt in cs.ERP (Android)

struct Pre: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
}

/// Formular in der Seite. Nennt die Antwort Prüfschritte (probe), misst dieses Gerät selbst und liefert die Werte nach.
struct InlineForm: View {
    let a: JSON
    @State private var values: [String: String]
    @State private var busy = false
    @State private var state: (Int, String)?

    init(a: JSON) {
        self.a = a
        _values = State(initialValue: Dictionary(a.list("fields").map { ($0.str("key"), $0.str("value")) }, uniquingKeysWith: { _, b in b }))
    }

    var body: some View {
        let fields = a.list("fields").filter { f in !(f.str("key") == "eigene" && values["ports"] != "eigene" || f.str("key") == "eigener" && values["server"] != "eigener") }
        ForEach(fields, id: \.self) { f in ActionField(f: f, value: Binding(get: { values[f.str("key")] ?? "" }, set: { values[f.str("key")] = $0 })) }
        BusyButton(title: a.str("label"), icon: "magnifyingglass", busy: busy) { send(fields) }
        if busy, let (p, t) = state { VStack(alignment: .leading) { ProgressView(value: Double(p), total: 100); Muted("\(t) · \(p) %") } }
    }

    private func send(_ fields: [JSON]) {
        if let f = fields.first(where: { $0.bool("required") && $0.str("type") != "bool" && (values[$0.str("key")] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }) { return say("Bitte ausfüllen: " + f.str("label")) }
        perform($busy) {
            UIApplication.shared.isIdleTimerDisabled = true                      // ein Netzwerkscan dauert länger als die Bildschirmsperre
            defer { UIApplication.shared.isIdleTimerDisabled = false; state = nil }
            let r = try await Repo.shared.action("POST", a.str("path"), body: .object(values.mapValues { .string($0) }))["data"]
            var url = r.str("url")
            if let probe = r.obj("probe") {
                let results = await Probe(agent: "cs.ERP MA", gateway: Self.router()) { p, t in Task { @MainActor in state = (p, t) } }.run(probe.list("steps"))
                url = try await Repo.shared.action("POST", probe.str("path"), body: ["results": results])["data"].str("url")
            }
            guard url.hasPrefix("/") else { return }
            if case .server(let ref) = Nav.shared.top, ref.hasPrefix("/tools/ergebnis/") { Nav.shared.back() }
            ServerLink.open(url)
        }
    }

    /// Router im WLAN oder am Kabel, auch wenn Mobilfunk oder VPN Vorrang haben
    private static func router() async -> String? {
        for kind in [NWInterface.InterfaceType.wifi, .wiredEthernet] {
            let m = NWPathMonitor(requiredInterfaceType: kind)
            let found: String? = await withCheckedContinuation { c in
                m.pathUpdateHandler = { p in
                    m.pathUpdateHandler = nil
                    m.cancel()
                    c.resume(returning: p.gateways.lazy.compactMap { if case .hostPort(.ipv4(let a), _) = $0 { return a.rawValue.map { String($0) }.joined(separator: ".") }; return nil }.first)
                }
                m.start(queue: DispatchQueue(label: "cs.erp.router"))
            }
            if let found { return found }
        }
        return nil
    }
}

// MARK: Ablaufdiagramm

/// Eine Spalte je Stelle, ein Pfeil je Nachricht; ein Tipp zeigt die Nachricht.
struct Ladder: View {
    let hosts: [JSON]
    let steps: [JSON]
    @State private var shown: Shown?
    private struct Shown: Identifiable { let id = UUID(); let s: JSON }
    private let times: CGFloat = 68, row: CGFloat = 44
    /// Zwei Beteiligte passen aufs iPhone, ab dreien lässt sich seitlich schieben
    private var column: CGFloat { hosts.count < 3 ? 121 : 150 }

    var body: some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    Color.clear.frame(width: times, height: 1)
                    ForEach(Array(hosts.enumerated()), id: \.offset) { _, h in
                        VStack { Text(h.str("name")).font(.caption.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.center); Text(h.str("role")).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }.frame(width: column - 8).padding(.horizontal, 4)
                    }
                }.padding(.bottom, 4)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, s in
                        if s.str("text").isEmpty { line(s) } else { Button { shown = Shown(s: s) } label: { line(s) }.buttonStyle(.plain).accessibilityHint("Nachricht zeigen") }
                    }
                }.frame(width: times + column * CGFloat(max(1, hosts.count)))
            }
        }
        .sheet(item: $shown) { x in
            NavigationStack {
                ScrollView { Pre(x.s.str("text")).frame(maxWidth: .infinity, alignment: .leading).padding() }
                    .navigationTitle(x.s.str("label")).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Schließen") { shown = nil } } }
            }.presentationDetents([.medium, .large])
        }
    }

    private func x(_ n: Int) -> CGFloat { times + column * CGFloat(n) + column / 2 }

    private func line(_ s: JSON) -> some View {
        let from = s.int("from"), to = s.int("to"), media = s.str("level") == "media"
        let plain = ["", "info"].contains(s.str("level"))
        let color: Color = media ? .purple : plain ? .accentColor : ServerLink.color(s.str("level"))
        return ZStack(alignment: .topLeading) {
            Canvas { c, size in
                for i in hosts.indices { c.stroke(Path { $0.move(to: CGPoint(x: x(i), y: 0)); $0.addLine(to: CGPoint(x: x(i), y: size.height)) }, with: .color(.secondary.opacity(0.35)), lineWidth: 1) }
                let y = size.height - 8, a = x(from), b = from == to ? a + 34 : x(to), d: CGFloat = b > a ? -8 : 8
                c.stroke(Path { $0.move(to: CGPoint(x: a, y: y)); $0.addLine(to: CGPoint(x: b, y: y)) }, with: .color(color.opacity(media ? 0.6 : 1)), lineWidth: media ? 4 : 2)
                c.fill(Path { $0.move(to: CGPoint(x: b, y: y)); $0.addLine(to: CGPoint(x: b + d, y: y - 5)); $0.addLine(to: CGPoint(x: b + d, y: y + 5)); $0.closeSubpath() }, with: .color(color))
            }
            Text(s.str("time")).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7).padding(.trailing, 4).frame(width: times, height: row, alignment: .leading)
            Text(s.str("label") + (s.str("note").isEmpty ? "" : " · " + s.str("note"))).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: column * CGFloat(max(1, abs(to - from))) - 12, alignment: from == to ? .leading : .center).offset(x: x(min(from, to)) + 6, y: 10)
        }
        .frame(width: times + column * CGFloat(max(1, hosts.count)), height: row).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: Ton

/// Ein Tonstück aus einem Mitschnitt
struct SoundButton: View {
    let a: JSON
    @State private var player: AVAudioPlayer?
    @State private var at = 0.0
    @State private var busy = false
    @State private var drag = false

    var body: some View {
        if let p = player {
            HStack(spacing: 12) {
                Button { if p.isPlaying { p.pause() } else { p.play() } } label: { Image(systemName: p.isPlaying ? "pause.fill" : "play.fill") }.accessibilityLabel(p.isPlaying ? "Anhalten" : "Abspielen")
                Slider(value: $at, in: 0...max(p.duration, 0.1)) { on in drag = on; if !on { p.currentTime = at } }
                Text("\(clock(at)) / \(clock(p.duration))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button { stop() } label: { Image(systemName: "xmark") }.accessibilityLabel("Schließen")
            }
            .buttonStyle(.borderless)
            .task { while !Task.isCancelled { if !drag { at = p.currentTime }; try? await Task.sleep(nanoseconds: 200_000_000) } }
            .onDisappear { stop() }
        } else {
            BusyButton(title: a.str("label"), icon: "play.fill", busy: busy, prominent: false) {
                guard Phone.shared.talks.isEmpty else { return say("Während eines Gesprächs lässt sich kein Mitschnitt abspielen.") }
                perform($busy) {
                    let f = try await Repo.shared.file(a.str("path"), name: a.str("file").isEmpty ? "ton.wav" : a.str("file"))
                    try AVAudioSession.sharedInstance().setCategory(.playback)
                    try AVAudioSession.sharedInstance().setActive(true)
                    let p = try AVAudioPlayer(contentsOf: f)
                    p.play()
                    player = p
                }
            }
        }
    }

    private func stop() {
        guard player != nil else { return }
        player?.stop(); player = nil; at = 0
        if Phone.shared.talks.isEmpty { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
    private func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}

// MARK: Kennwörter

struct PasswordTool: View {
    @State private var r = PasswordRule()
    @State private var list = PasswordTool.fresh(PasswordRule())

    private static func fresh(_ r: PasswordRule) -> [String] { (0..<r.count).map { _ in r.make() } }
    private static let presets: [(String, PasswordRule)] = [("Üblich: 16 Zeichen", PasswordRule()), ("Sehr sicher: 24 Zeichen", PasswordRule(length: 24, digits: 4, marks: 4, clear: false)),
                                                            ("Gut vorzulesen", PasswordRule(length: 20, digits: 3, marks: 0)), ("WLAN: 63 Zeichen", PasswordRule(length: 63, digits: 8, marks: 0))]

    var body: some View {
        let bits = r.bits
        Section {
            ForEach(Array(list.enumerated()), id: \.offset) { _, p in
                HStack {
                    Text(p).font(.system(.body, design: .monospaced)).textSelection(.enabled).privacySensitive()
                    Spacer()
                    Button {
                        // nur auf diesem Gerät und nach zwei Minuten wieder weg
                        UIPasteboard.general.setItems([["public.utf8-plain-text": p]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                        say("Kennwort kopiert, zwei Minuten lang einfügbar.")
                    } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.borderless).accessibilityLabel("Kopieren")
                }
            }
            Text((bits < 50 ? "Schwach" : bits < 75 ? "Brauchbar" : "Stark") + " (etwa \(bits) Bit)." + (bits < 50 ? " Länger ist sicherer." : "")).font(.footnote).foregroundStyle(bits < 50 ? .orange : .secondary)
            BusyButton(title: "Neue Kennwörter", icon: "arrow.clockwise", prominent: false) { list = Self.fresh(r) }
        }
        Section("Vorgabe") {
            Menu("Vorlage wählen") { ForEach(Self.presets, id: \.0) { t, p in Button(t) { var n = p; n.count = r.count; n.allowed = r.allowed; r = n } } }
            Stepper("Länge: \(r.length)", value: $r.length, in: 4...128)
            Stepper("Ziffern: \(r.digits)", value: $r.digits, in: 0...16)
            Stepper("Sonderzeichen: \(r.marks)", value: $r.marks, in: 0...16)
            Picker("Anzahl", selection: $r.count) { ForEach([1, 3, 5, 10, 20], id: \.self) { Text("\($0)").tag($0) } }
            LabeledContent("Erlaubte Sonderzeichen") { TextField("Zeichen", text: $r.allowed).multilineTextAlignment(.trailing).autocorrectionDisabled().textInputAutocapitalization(.never) }
            Toggle("Kleinbuchstaben", isOn: $r.lower)
            Toggle("Großbuchstaben", isOn: $r.upper)
            Toggle("Verwechselbare Zeichen weglassen", isOn: $r.clear)
        }
        .onChange(of: r) { _, n in list = Self.fresh(n) }
    }
}
