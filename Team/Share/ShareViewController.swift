import SwiftUI
import UIKit
import UniformTypeIdentifiers
import CsKit

/// Teilen → „In cs.ERP ablegen“: Dateien und Fotos aus jeder App in den Posteingang oder zu einer Kund:in bzw. einem ihrer Ordner.
/// Nutzt den Zugang, den die App für die Erweiterungen hinterlegt (nur Mitarbeiter:innen).
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let host = UIHostingController(rootView: ShareRoot(items: items, done: { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }, cancel: { [weak self] in
            self?.extensionContext?.cancelRequest(withError: NSError(domain: AppIds.bundle + ".share", code: NSUserCancelledError))
        }))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

/// Geteilte Anhänge in eigene Dateien im Zwischenspeicher kopieren.
enum SharedFiles {
    static func load(_ items: [NSExtensionItem]) async -> [URL] {
        var out: [URL] = []
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("teilen/\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for item in items {
            for p in item.attachments ?? [] {
                let type = p.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .data) == true } ?? UTType.data.identifier
                if let url = await copy(p, type: type, into: dir) { out.append(url) }
                if out.count >= 20 { return out }
            }
        }
        return out
    }

    private static func copy(_ p: NSItemProvider, type: String, into dir: URL) async -> URL? {
        await withCheckedContinuation { c in
            p.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                guard let url else { return c.resume(returning: nil) }
                var name = p.suggestedName ?? url.lastPathComponent
                if (name as NSString).pathExtension.isEmpty, let ext = UTType(type)?.preferredFilenameExtension ?? url.pathExtension.nilIfEmpty { name += "." + ext }
                let safe = String(name.map { $0.isLetter || $0.isNumber || ". _-".contains($0) ? $0 : "_" }.suffix(120))
                let target = dir.appendingPathComponent(safe.isEmpty ? "datei" : safe)
                try? FileManager.default.removeItem(at: target)
                c.resume(returning: (try? FileManager.default.copyItem(at: url, to: target)) != nil ? target : nil)
            }
        }
    }
}

private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }

struct ShareRoot: View {
    let items: [NSExtensionItem]
    let done: () -> Void
    let cancel: () -> Void
    @State private var files: [URL] = []
    @State private var trail: [AblageItem] = []
    @State private var here: AblageItem?
    @State private var list: [AblageItem] = []
    @State private var query = ""
    @State private var error: String?
    @State private var busy = false
    @State private var loading = true

    private var api: Api? { SharedAccess.api }
    private var ref: String { trail.last?.ref ?? "wurzel" }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if files.isEmpty && loading { ProgressView() }
                    ForEach(files, id: \.self) { f in Label(f.lastPathComponent, systemImage: "doc").lineLimit(1) }
                }
                if api == nil {
                    Text("Bitte zuerst die App cs.ERP MA verbinden.").foregroundStyle(.secondary)
                } else {
                    Section(here?.name ?? "cs.ERP MA") {
                        if ref == "kunden" { TextField("Kund:in suchen", text: $query).onSubmit { Task { await load() } } }
                        ForEach(list.filter(\.folder), id: \.ref) { e in
                            Button { trail.append(e); Task { await load() } } label: {
                                Label(e.name, systemImage: e.ref == "posteingang" ? "tray.and.arrow.down" : e.ref == "kunden" ? "person.2" : "folder")
                            }
                        }
                        if !loading && list.filter(\.folder).isEmpty { Text("Keine Unterordner.").foregroundStyle(.secondary) }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("In cs.ERP ablegen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if trail.isEmpty { Button("Abbrechen", action: cancel) } else { Button("Zurück") { trail.removeLast(); Task { await load() } } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "Lädt …" : "Hier ablegen") { Task { await store() } }
                        .disabled(busy || files.isEmpty || here?.acceptsFiles != true)
                }
            }
            .task {
                files = await SharedFiles.load(items)
                await load()
            }
        }
    }

    private func load() async {
        guard let api else { loading = false; return }
        loading = true
        defer { loading = false }
        do {
            let (me, items) = AblageItem.page(try await api.get(AblageItem.listPath(ref, query: query)))
            here = me
            list = items
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func store() async {
        guard let api, let target = here, target.acceptsFiles else { return }
        busy = true
        defer { busy = false }
        do {
            for f in files { _ = try await api.call("POST", "/api/v1/app/ablage", body: ["ref": .string(target.ref)], files: [Upload(f)], field: "file") }
            if let dir = files.first?.deletingLastPathComponent() { try? FileManager.default.removeItem(at: dir) }
            done()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
