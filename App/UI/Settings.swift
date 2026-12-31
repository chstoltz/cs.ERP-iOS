import SwiftUI
import CsKit

struct AppEntries: View {
    @Environment(Repo.self) private var repo
    var body: some View {
        NavLink(Screen.queue) {
            Label {
                Text("Übertragung")
                Text(repo.outbox.isEmpty ? "Alles übertragen" : "\(repo.outbox.count) noch nicht übertragen")
            } icon: { Image(systemName: "arrow.triangle.2.circlepath") }
        }
        NavLink(Screen.settings) { Label("Einstellungen", systemImage: "gear") }
    }
}

/// Warteschlange: was noch zum Server muss und was er abgelehnt hat.
struct QueueScreen: View {
    @Environment(Repo.self) private var repo
    @State private var busy = false
    @State private var discard: Outgoing?

    var body: some View {
        Page("Noch nicht übertragen") {
            if repo.outbox.isEmpty {
                Notice(text: "Alles übertragen.", icon: "checkmark.circle", color: .green)
            } else {
                BusyButton(title: "Jetzt senden", icon: "arrow.triangle.2.circlepath", busy: busy) { perform($busy) { await repo.flush() } }
            }
            ForEach(repo.outbox) { o in
                VStack(alignment: .leading, spacing: 6) {
                    Text(o.title).font(.headline)
                    Muted(Fmt.stamp(o.created) + (o.files.isEmpty ? "" : " · \(o.files.count) Anhänge"))
                    if let e = o.error { Text("Abgelehnt: \(e)").foregroundStyle(.red) }
                    HStack {
                        if o.error != nil {
                            BusyButton(title: "Erneut senden", icon: "arrow.triangle.2.circlepath", busy: busy, prominent: false) { perform($busy) { await repo.retry(o.id) } }
                        }
                        BusyButton(title: "Verwerfen", icon: "trash", prominent: false, role: .destructive) { discard = o }
                    }
                    .buttonStyle(.borderless)
                }
                .swipeActions(edge: .trailing) { Button(role: .destructive) { discard = o } label: { Label("Verwerfen", systemImage: "trash") } }
            }
        }
        .alert("Änderung verwerfen?", isPresented: Binding(get: { discard != nil }, set: { if !$0 { discard = nil } }), presenting: discard) { o in
            Button("Verwerfen", role: .destructive) { repo.discard(o.id) }
            Button("Abbrechen", role: .cancel) {}
        } message: { o in Text("„\(o.title)“ wird nicht übertragen.") }
    }
}

struct SettingsScreen: View {
    @Environment(Repo.self) private var repo
    @AppStorage("theme") private var theme = "auto"

    var body: some View {
        if let s = repo.session {
            Page("Einstellungen") {
                Section {
                    Text(s.name).font(.headline)
                    Muted([s.user.str("role_label"), s.user.str("email")].filter { !$0.isEmpty }.joined(separator: " · "))
                    Muted(repo.store.server.replacingOccurrences(of: "https://", with: "") + " · " + (s.boot.obj("device")?.str("name") ?? ""))
                }
                ProfileSettings(s: s)
                Section("App-Sperre") { LockSettings() }
                Section("Benachrichtigungen") { PushSettings() }
                VisitSettings(s: s)
                Section("Darstellung") {
                    Picker("Darstellung", selection: $theme) {
                        Text("Wie iOS").tag("auto")
                        Text("Hell").tag("light")
                        Text("Dunkel").tag("dark")
                    }
                    .pickerStyle(.segmented)
                }
                Section("App") {
                    LabeledContent("Version", value: AppInfo.version)
                    if let u = URL(string: s.company.str("privacy_url")), u.scheme == "https" { Link("Datenschutz", destination: u) }
                    if let u = URL(string: s.company.str("imprint_url")), u.scheme == "https" { Link("Impressum", destination: u) }
                    DisclosureGroup("Lizenz und Quellcode") {
                        Muted(AppInfo.license)
                        Link("Lizenztext (englisch)", destination: URL(string: "https://www.gnu.org/licenses/agpl-3.0.html")!)
                    }
                    #if KUNDEN
                    Muted("Kartendaten © OpenStreetMap-Mitwirkende (ODbL). Die App verwendet keine fremden Bibliotheken.")
                    #else
                    Muted("Kartendaten © OpenStreetMap-Mitwirkende (ODbL). Telefonieren mit liblinphone © Belledonne Communications (AGPL-3.0-or-later).")
                    Link("Quellcode von liblinphone", destination: URL(string: "https://gitlab.linphone.org/BC/public/linphone-sdk")!)
                    #endif
                }
                Section { SignOut() }
                Section { ResetApp() }
            }
        }
    }
}

private struct PushSettings: View {
    @State private var allowed: Bool?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            switch allowed {
            case .some(true): Label("Benachrichtigungen sind erlaubt.", systemImage: "bell.badge")
            case .some(false):
                Label("Benachrichtigungen sind ausgeschaltet.", systemImage: "bell.slash").foregroundStyle(.orange)
                Button("iOS-Einstellungen öffnen") { Open.url(UIApplication.openNotificationSettingsURLString) }
            case .none: ProgressView()
            }
            Muted(Product.pushHint)
        }
        .task(id: phase) { allowed = await Notifier.allowed() }
    }
}

private struct SignOut: View {
    @Environment(Repo.self) private var repo
    @State private var busy = false
    @State private var ask = false

    var body: some View {
        BusyButton(title: "Abmelden", icon: "rectangle.portrait.and.arrow.right", busy: busy, prominent: false, role: .destructive) { ask = true }
            .frame(maxWidth: .infinity)
            .alert("Abmelden?", isPresented: $ask) {
                Button("Abmelden", role: .destructive) { perform($busy) { await repo.signOut() } }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text("Alle Daten dieser App werden vom Gerät gelöscht." + (repo.outbox.isEmpty ? "" : " \(repo.outbox.count) noch nicht übertragene Änderungen gehen verloren!"))
            }
    }
}

/// Alles löschen wie nach einer Neuinstallation – auch ohne Anmeldung erreichbar (Einrichtung).
struct ResetApp: View {
    @Environment(Repo.self) private var repo
    @State private var busy = false
    @State private var ask = false

    var body: some View {
        BusyButton(title: "App zurücksetzen", icon: "trash", busy: busy, prominent: false, role: .destructive) { ask = true }
            .frame(maxWidth: .infinity)
            .alert("App zurücksetzen?", isPresented: $ask) {
                Button("Zurücksetzen", role: .destructive) { perform($busy) { await repo.reset(); say("App wurde zurückgesetzt.") } }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text("Verbindung, zwischengespeicherte Daten und alle Einstellungen dieser App werden gelöscht – wie nach einer Neuinstallation."
                     + (repo.outbox.isEmpty ? "" : " \(repo.outbox.count) noch nicht übertragene Änderungen gehen verloren!"))
            }
    }
}
