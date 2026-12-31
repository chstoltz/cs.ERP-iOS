import SwiftUI
import PencilKit
import CsKit

/// Unterschrift als Linienzüge; `png()` macht daraus ein PNG (weißer Grund, schwarze Linie) in Base64.
@Observable
final class Signature {
    var strokes: [[CGPoint]] = []
    var current: [CGPoint] = []
    var size: CGSize = .zero
    var empty: Bool { !strokes.contains { $0.count > 1 } && current.count < 2 }

    func clear() { strokes = []; current = [] }

    @MainActor func png() -> String? {
        guard !empty, size.width > 0 else { return nil }
        let lines = strokes
        let view = Canvas { ctx, _ in
            for line in lines where line.count > 1 {
                var p = Path()
                p.addLines(line)
                ctx.stroke(p, with: .color(.black), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size.width, height: size.height)
        .background(Color.white)
        let renderer = ImageRenderer(content: view)
        renderer.scale = min(2, 900 / size.width)
        return renderer.uiImage?.pngData()?.base64EncodedString()
    }
}

struct SignaturePad: View {
    @Bindable var state: Signature

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color.white
                Canvas { ctx, _ in
                    for line in state.strokes + [state.current] where line.count > 1 {
                        var p = Path()
                        p.addLines(line)
                        ctx.stroke(p, with: .color(.black), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    }
                }
                if state.empty { Text("Hier unterschreiben").foregroundStyle(.gray) }
                VStack {
                    Spacer()
                    HStack(spacing: 6) { Text("✕").foregroundStyle(.gray); Rectangle().fill(Color.gray.opacity(0.4)).frame(height: 1) }
                        .padding(.horizontal, 14).padding(.bottom, 30)
                }
            }
            .frame(height: 180)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.4)))
            .background(GeometryReader { g in Color.clear.onAppear { state.size = g.size }.onChange(of: g.size) { _, s in state.size = s } })
            .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { state.current.append($0.location) }
                .onEnded { _ in
                    if state.current.count == 1, let p = state.current.first { state.current.append(CGPoint(x: p.x + 1, y: p.y + 1)) }
                    state.strokes.append(state.current)
                    state.current = []
                })
            .accessibilityLabel("Unterschriftsfeld")
            HStack {
                Muted("Mit dem Finger unterschreiben")
                Spacer()
                Button("Löschen", systemImage: "trash") { state.clear() }.disabled(state.empty).buttonStyle(.borderless)
            }
        }
    }
}

/// Auschecken mit Leistungsnachweis: Arbeiten, Unterschrift des Kunden (oder „nicht anwesend“), Name.
struct CheckoutSheet: View {
    let a: JSON
    @Binding var shown: Bool
    @Binding var busy: Bool
    @Environment(Repo.self) private var repo
    @State private var notes = ""
    @State private var signer = ""
    @State private var nachweis = true
    /// nil: wie bei der Terminvereinbarung festgelegt (signature)
    @State private var absent: Bool?
    @State private var pad = Signature()
    @State private var pencil = PKDrawing()
    private let iPad = UIDevice.current.userInterfaceIdiom == .pad

    private var skip: Bool { absent ?? !a.bool("signature", true) }
    private var signed: Bool { iPad ? !pencil.strokes.isEmpty : !pad.empty }

    var body: some View {
        let customer = a.int("customer_id") > 0
        let ready = !customer || !nachweis || skip || (signed && !signer.trimmingCharacters(in: .whitespaces).isEmpty)
        NavigationStack {
            Form {
                Section(a.str("subject")) {
                    TextField("Was wurde erledigt?", text: $notes, axis: .vertical).lineLimit(4...10)
                }
                if customer {
                    Section {
                        Toggle("Leistungsnachweis erstellen", isOn: $nachweis)
                        if nachweis {
                            Toggle(isOn: Binding(get: { skip }, set: { absent = $0 })) {
                                VStack(alignment: .leading) {
                                    Text("Ohne Unterschrift abschließen")
                                    Muted(a.bool("signature", true) ? "z. B. Kund:in nicht anwesend – der Nachweis vermerkt das" : "Bei der Terminvereinbarung so festgelegt")
                                }
                            }
                            if !skip {
                                if iPad {
                                    // Apple Pencil oder Finger
                                    PencilCanvas(drawing: $pencil).frame(height: 220).clipShape(RoundedRectangle(cornerRadius: 10))
                                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.4)))
                                        .overlay { if pencil.strokes.isEmpty { Text("Hier unterschreiben").foregroundStyle(.gray).allowsHitTesting(false) } }
                                    Button("Löschen", systemImage: "trash") { pencil = PKDrawing() }.disabled(pencil.strokes.isEmpty).buttonStyle(.borderless)
                                } else {
                                    SignaturePad(state: pad)
                                }
                                TextField("Name des Unterschreibenden", text: $signer).textContentType(.name)
                            }
                        }
                    } header: { Text("Leistungsnachweis") } footer: {
                        Text(nachweis ? "PDF in der Kundenakte (auch im Kundenportal) und im DMS ablegen." : "Ohne Nachweis auschecken.")
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Auschecken")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(signed)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { shown = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Auschecken") {
                        let at = Date()
                        let text = notes.trimmingCharacters(in: .whitespacesAndNewlines)
                        let withReport = customer && nachweis
                        let signature = withReport && !skip ? (iPad ? pencil.png()?.base64EncodedString() : pad.png()) : nil
                        let name = signer.trimmingCharacters(in: .whitespaces)
                        let id = a.int("id")
                        shown = false
                        perform($busy) {
                            let p = await Location.current()
                            report(await repo.checkOut(id, title: a.title, at: at, notes: text, lat: p?.coordinate.latitude, lng: p?.coordinate.longitude,
                                                       signature: signature, signer: name, report: withReport),
                                   "Ausgecheckt um \(Fmt.time(at))." + (withReport ? " Leistungsnachweis abgelegt." : ""))
                        }
                    }
                    .disabled(!ready)
                }
            }
        }
    }
}

/// Fotos und Dateien zum Einsatz (vorher/nachher) samt Leistungsnachweis.
struct VisitFiles: View {
    let a: JSON
    @Environment(Repo.self) private var repo
    @State private var r: Remote
    @State private var files: [URL] = []
    @State private var phase: String
    @State private var busy = false

    init(a: JSON) {
        self.a = a
        _r = State(initialValue: Remote("/api/v1/termine/\(a.int("id"))/dateien"))
        _phase = State(initialValue: a.str("checkout_at").isEmpty ? "vorher" : "nachher")
    }

    var body: some View {
        let id = a.int("id")
        let write = repo.session?.writes("termine") == true && a.int("customer_id") > 0
        Section("Fotos und Dateien") {
            if r.rows.isEmpty { Muted(r.loading ? "Wird geladen …" : "Noch keine.") }
            ForEach(r.rows, id: \.self) { f in
                let label = f.bool("report") ? "Leistungsnachweis" : (["vorher": "Vorher", "nachher": "Nachher"][f.str("phase")] ?? "Sonstiges")
                FileButton(title: "\(f.str("name")) – \(label) (\(Fmt.size(f.int("size"))))", path: f.str("url"), name: f.str("name"))
            }
            if write {
                Picker("Phase", selection: $phase) {
                    Text("Vorher").tag("vorher")
                    Text("Nachher").tag("nachher")
                    Text("Sonstiges").tag("sonstiges")
                }
                .pickerStyle(.segmented)
                AttachmentPicker(files: $files)
                if !files.isEmpty {
                    BusyButton(title: "Hochladen", icon: "arrow.up.doc", busy: busy) {
                        let attached = files
                        perform($busy) {
                            let sent = await repo.send("POST", "/api/v1/termine/\(id)/dateien", body: json(("phase", .string(phase))), title: "Fotos: \(a.str("subject"))", files: attached)
                            if report(sent, attached.count == 1 ? "Datei hochgeladen." : "\(attached.count) Dateien hochgeladen.") { files = [] }
                            await r.load()
                        }
                    }
                }
            }
        }
        .task(id: repo.version) { await r.load() }
    }
}
