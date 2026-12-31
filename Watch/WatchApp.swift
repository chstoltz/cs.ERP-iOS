import SwiftUI
import WidgetKit
import CsKit

/// Apple Watch: Einsätze von heute und morgen mit Ein- und Auschecken (Mitarbeiter) bzw. die nächsten Termine (Kunden).
/// Mit eigenem Zugang arbeitet die Uhr ohne iPhone (eigene Verbindung zu cs.ERP); sonst kommen die Daten vom iPhone.
@main
struct CsErpWatchApp: App {
    @State private var phone = Phone.shared
    @Environment(\.scenePhase) private var phase

    init() { Phone.shared.start() }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                if phone.snapshot.role == WatchHome.role { WatchHome() } else { NotConnected() }
            }
            .environment(phone)
            .alert(phone.notice ?? "", isPresented: Binding(get: { phone.notice != nil }, set: { if !$0 { phone.notice = nil } })) {
                Button("OK", role: .cancel) {}
            }
        }
        .onChange(of: phase) { _, now in
            if now == .active { Task { await phone.refresh() } }
        }
    }
}

struct NotConnected: View {
    @Environment(Phone.self) private var phone

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Image(systemName: "applewatch.radiowaves.left.and.right").font(.title2).foregroundStyle(.tint)
                Text(AppIds.name).font(.headline)
                Text("Die Uhr verbindet sich einmalig über das iPhone und arbeitet danach auch ohne iPhone.")
                    .font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button { Task { await phone.pair() } } label: { Label("Über iPhone verbinden", systemImage: "iphone") }
                    .disabled(phone.busy)
                NavigationLink { SignIn() } label: { Label("Hier anmelden", systemImage: "person.badge.key") }
                if phone.busy { ProgressView() }
            }
            .padding()
        }
    }
}

/// Anmeldung direkt auf der Uhr (Server, E-Mail, Passwort, ggf. Code) – ohne iPhone.
struct SignIn: View {
    @Environment(Phone.self) private var phone
    @Environment(\.dismiss) private var dismiss
    @State private var server = ""
    @State private var email = ""
    @State private var password = ""
    @State private var challenge = ""
    @State private var code = ""
    @State private var methods: [String] = []
    @State private var error = ""

    var body: some View {
        Form {
            if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red) }
            if challenge.isEmpty {
                TextField("Server", text: $server).textInputAutocapitalization(.never)
                TextField("E-Mail-Adresse", text: $email).textInputAutocapitalization(.never)
                SecureField("Passwort", text: $password)
                Button("Anmelden") { attempt { try await login() } }
                    .disabled(phone.busy || server.isEmpty || email.isEmpty || password.isEmpty)
            } else {
                Text(methods == ["email"] ? "Code aus der E-Mail eingeben." : "Code aus der Authenticator-App eingeben.").font(.footnote)
                TextField("Code", text: $code)
                Button("Bestätigen") { attempt { try await confirm() } }.disabled(phone.busy || code.count < 6)
            }
            if phone.busy { ProgressView() }
        }
        .navigationTitle("Anmelden")
    }

    private func attempt(_ block: @escaping @MainActor () async throws -> Void) {
        error = ""
        Task { @MainActor in
            do { try await block() } catch let e as ApiError {
                error = e.message
                if e.status == 410 { challenge = "" }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func login() async throws {
        guard let url = Api.normalizeServer(server) else { error = "Bitte die Adresse des Servers angeben, z. B. erp.firma.de."; return }
        let d = try await phone.signIn(server: url, path: "anmelden", body: ["email": .string(email), "password": .string(password)])
        if d.str("status") == "2fa" {
            challenge = d.str("challenge")
            methods = d["methods"].strings
            server = url
        } else if phone.direct { dismiss() }
    }

    private func confirm() async throws {
        _ = try await phone.signIn(server: server, path: "anmelden/code", body: ["challenge": .string(challenge), "code": .string(code)])
        if phone.direct { dismiss() }
    }
}

/// Abmelden: nur die Uhr trennen, das iPhone bleibt verbunden.
struct SignOutButton: View {
    @Environment(Phone.self) private var phone
    @State private var ask = false

    var body: some View {
        if phone.direct {
            Button(role: .destructive) { ask = true } label: { Label("Uhr abmelden", systemImage: "rectangle.portrait.and.arrow.right") }
                .confirmationDialog("Die Uhr von cs.ERP trennen? Das iPhone bleibt verbunden.", isPresented: $ask) {
                    Button("Abmelden", role: .destructive) { Task { await phone.signOut() } }
                }
        }
    }
}

/// Stand, Warteschlange, ohne Netz
struct StatusFooter: View {
    @Environment(Phone.self) private var phone

    var body: some View {
        let s = phone.snapshot
        VStack(alignment: .leading, spacing: 2) {
            Text("Stand \(Fmt.stamp(s.at))")
            if s.pending > 0 { Label("\(s.pending) noch nicht gesendet", systemImage: "arrow.up.circle") }
            if phone.direct {
                if s.offline { Label("Keine Verbindung", systemImage: "wifi.slash") }
            } else {
                if s.offline { Label("iPhone offline", systemImage: "wifi.slash") }
                if !phone.reachable { Label("iPhone nicht in Reichweite", systemImage: "iphone.slash") }
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}

extension JSON {
    var rowId: Int { int("id") }
}
