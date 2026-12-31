import SwiftUI
import CsKit

/// Am fremden PC anmelden: QR-Code der cs.ERP-Anmeldeseite scannen, laufende Gastsitzungen sehen und beenden.
struct WebLoginSheet: View {
    @Environment(Repo.self) private var repo
    @Environment(\.dismiss) private var dismiss
    @State private var sessions: [JSON] = []
    @State private var busy = false
    @State private var scanned = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if Scanner.available {
                        if busy {
                            ProgressView("PC wird angemeldet …").frame(maxWidth: .infinity, minHeight: 260)
                        } else if !scanned {
                            Scanner { code in approve(code) }
                                .frame(height: 300)
                                .listRowInsets(EdgeInsets())
                        }
                    } else {
                        Muted("Die Kamera steht nicht zur Verfügung.")
                    }
                } footer: {
                    Text("Am fremden PC die cs.ERP-Anmeldeseite öffnen, „Login per QR-Code“ wählen und den QR-Code scannen. Die Sitzung endet nach 30 Minuten ohne Aktivität, spätestens nach 8 Stunden.")
                }
                if !sessions.isEmpty {
                    Section("Angemeldete PCs") {
                        ForEach(sessions, id: \.self) { s in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(s.str("browser"))
                                    Muted("\(s.str("ip")) · seit \(Fmt.time(s.time("since"))) Uhr, bis spätestens \(Fmt.time(s.time("ends"))) Uhr")
                                }
                                Spacer()
                                Button("Abmelden", role: .destructive) { end(s.int("id")) }.buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Am PC anmelden")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } } }
            .task { await load() }
        }
    }

    private func load() async {
        sessions = (try? await repo.direct("GET", "/api/v1/app/qr").obj("data")?.list("sessions")) ?? []
    }

    private func approve(_ code: String) {
        scanned = true
        perform($busy) {
            defer { scanned = false }
            let r = try await repo.direct("POST", "/api/v1/app/qr", body: json(("code", .string(code))))
            say(r.obj("data")?.str("message") ?? "Der PC wird angemeldet.")
            dismiss()
        }
    }

    private func end(_ id: Int) {
        perform($busy) {
            let r = try await repo.direct("DELETE", "/api/v1/app/qr/\(id)")
            say(r.obj("data")?.str("message") ?? "Der PC wurde abgemeldet.")
            await load()
        }
    }
}
