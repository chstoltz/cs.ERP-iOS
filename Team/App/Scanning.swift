import SwiftUI
import PencilKit
import VisionKit
import CsKit

/// Text mit der Kamera erkennen (Seriennummer vom Typenschild): Antippen übernimmt den markierten Text.
struct TextScanner: UIViewControllerRepresentable {
    let done: (String?) -> Void

    static var available: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let c = DataScannerViewController(recognizedDataTypes: [.text()], qualityLevel: .accurate, recognizesMultipleItems: true,
                                          isHighFrameRateTrackingEnabled: false, isHighlightingEnabled: true)
        c.delegate = context.coordinator
        try? c.startScanning()
        return c
    }

    func updateUIViewController(_ c: DataScannerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(done) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let done: (String?) -> Void
        init(_ done: @escaping (String?) -> Void) { self.done = done }

        func dataScanner(_ scanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            if case .text(let t) = item {
                scanner.stopScanning()
                done(Self.serial(t.transcript))
            }
        }

        /// „S/N: ABC123-45“ → „ABC123-45“
        static func serial(_ text: String) -> String {
            var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            for prefix in ["S/N", "SN", "Serial No.", "Serial Number", "Serial", "Seriennummer", "Ser.-Nr.", "Ser.Nr."] {
                if s.lowercased().hasPrefix(prefix.lowercased()) {
                    s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: " :.#").union(.whitespaces))
                    break
                }
            }
            return s
        }
    }
}

/// Feld mit Kamera-Knopf für Seriennummern
struct ScanField: View {
    let label: String
    @Binding var text: String
    @State private var scanning = false

    var body: some View {
        HStack {
            TextField(label, text: $text).textInputAutocapitalization(.characters).autocorrectionDisabled()
            if TextScanner.available {
                Button { scanning = true } label: { Image(systemName: "text.viewfinder") }
                    .buttonStyle(.borderless).accessibilityLabel("\(label) mit der Kamera lesen")
            }
        }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                TextScanner { found in
                    scanning = false
                    if let found, !found.isEmpty { text = found; Haptic.success() }
                }
                .ignoresSafeArea()
                .navigationTitle("Auf den Text tippen")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { scanning = false } } }
            }
        }
    }
}

/// Zeichenfläche mit PencilKit (Apple Pencil und Finger), z. B. für Unterschrift und Handnotiz.
struct PencilCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    var tool: PKTool = PKInkingTool(.pen, color: .black, width: 3)
    var fingers = true
    var picker = false

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: PencilCanvas
        let toolPicker = PKToolPicker()
        init(_ p: PencilCanvas) { parent = p }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) { parent.drawing = canvasView.drawing }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PKCanvasView {
        let v = PKCanvasView()
        v.drawing = drawing
        v.tool = tool
        v.drawingPolicy = fingers ? .anyInput : .pencilOnly
        v.backgroundColor = .white
        v.isOpaque = true
        v.overrideUserInterfaceStyle = .light            // schwarze Tinte auf Weiß, auch im dunklen Modus
        v.delegate = context.coordinator
        if picker {
            context.coordinator.toolPicker.setVisible(true, forFirstResponder: v)
            context.coordinator.toolPicker.addObserver(v)
            DispatchQueue.main.async { v.becomeFirstResponder() }
        }
        return v
    }

    func updateUIView(_ v: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        if v.drawing != drawing { v.drawing = drawing }
    }
}

extension PKDrawing {
    /// PNG auf weißem Grund in der Größe der Zeichnung (mit Rand)
    func png(scale: CGFloat = 2) -> Data? {
        guard !strokes.isEmpty else { return nil }
        let rect = bounds.insetBy(dx: -16, dy: -16)
        let ink = image(from: rect, scale: scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: rect.size))
            ink.draw(at: .zero)
        }.pngData()
    }
}

/// Handschriftliche Notiz zum Ticket (iPad mit Apple Pencil): als Bild an eine interne Notiz.
struct SketchScreen: View {
    let ticket: Int
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav
    @State private var drawing = PKDrawing()
    @State private var internalNote = true
    @State private var busy = false

    var body: some View {
        VStack(spacing: 0) {
            PencilCanvas(drawing: $drawing, fingers: false, picker: true)
            HStack {
                Toggle("Interne Notiz", isOn: $internalNote).fixedSize()
                Spacer()
                Button("Leeren", systemImage: "trash") { drawing = PKDrawing() }.disabled(drawing.strokes.isEmpty)
            }
            .padding()
        }
        .navigationTitle("Handnotiz")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                BusyButton(title: "Anhängen", icon: "paperclip", busy: busy) { save() }.disabled(drawing.strokes.isEmpty)
            }
        }
    }

    private func save() {
        guard let data = drawing.png() else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notiz/\(UUID().uuidString)", isDirectory: true)
        let url = dir.appendingPathComponent("Handnotiz-\(Fmt.stamp(Date()).filter(\.isNumber)).png")
        let id = ticket
        let body = json(("body", .string("Handschriftliche Notiz")), ("internal", .bool(internalNote)), ("send_mail", .bool(false)))
        perform($busy) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: url)
            if report(await repo.send("POST", "/api/v1/tickets/\(id)/antworten", body: body, title: "Handnotiz zu Ticket", ref: "ticket:\(id)", files: [url]), "Handnotiz angehängt.") {
                nav.back()
            }
        }
    }
}
