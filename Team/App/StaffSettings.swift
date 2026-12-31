import SwiftUI
import CsKit

struct StaffMore: View {
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav

    var body: some View {
        let s = repo.session
        Page("Mehr") {
            Section {
                NavLink(Screen.phone()) { Label("Telefon", systemImage: "phone") }
                if s?.reads("it") == true { NavLink(Screen.server("/tools")) { Label("Tools", systemImage: "wrench.and.screwdriver") } }
            }
            if s?.reads("it") == true {
                Section("IT-Dokumentation") {
                    ForEach(s?.boot.list("it_areas") ?? [], id: \.self) { a in
                        NavLink(Screen.itArea(a.str("key"), label: a.str("label"))) { Label(a.str("label"), systemImage: areaIcon(a.str("key"))) }
                    }
                }
            }
            if s?.reads("artikel") == true || s?.reads("belege") == true || s?.reads("einkauf") == true {
                Section("Ein- und Verkauf") {
                    if s?.reads("artikel") == true { NavLink(Screen.articles) { Label("Artikel", systemImage: "shippingbox") } }
                    if s?.reads("belege") == true { NavLink(Screen.documents(nil)) { Label("Belege", systemImage: "doc.text") } }
                    if s?.reads("einkauf") == true { NavLink(Screen.server("/einkauf")) { Label("Einkauf", systemImage: "cart") } }
                }
            }
            Section("App") { AppEntries() }
        }
    }
}

private struct MobileNumber: View {
    let current: String
    @Environment(Repo.self) private var repo
    @State private var number = ""
    @State private var busy = false

    var body: some View {
        Section {
            TextField("Meine Mobilnummer", text: $number).keyboardType(.phonePad).textContentType(.telephoneNumber)
            if number.trimmingCharacters(in: .whitespaces) != current {
                BusyButton(title: "Speichern", icon: "checkmark", busy: busy) {
                    let n = number.trimmingCharacters(in: .whitespaces)
                    perform($busy) {
                        _ = try await repo.direct("PATCH", "/api/v1/app/profil", body: ["mobile": .string(n)])
                        try await repo.refreshSession()
                        say("Gespeichert.")
                    }
                }
            }
        } header: { Text("Meine Mobilnummer") } footer: {
            Text("Ihre Kund:innen erreichen Sie über den Anruf-Knopf unter dieser Nummer. Leer = Firmennummer.")
        }
        .onAppear { number = current }
    }
}

/// Puffer für die Push-Nachricht „Zeit loszufahren“ (abschalten unter den Benachrichtigungen).
private struct DepartBuffer: View {
    let current: Int
    @Environment(Repo.self) private var repo
    @State private var value: Int?

    var body: some View {
        Section {
            Picker("Puffer", selection: Binding(get: { value ?? current }, set: { v in
                value = v
                perform {
                    _ = try await repo.direct("PATCH", "/api/v1/app/profil", body: ["depart_buffer": .number(Double(v))])
                    try await repo.refreshSession()
                    say("Gespeichert.")
                }
            })) {
                ForEach(Array(Set([0, 5, 10, 15, 20, 30, 45, 60, current])).sorted(), id: \.self) { m in Text(m == 0 ? "kein Puffer" : "\(m) Minuten").tag(m) }
            }
        } header: { Text("Losfahren") } footer: {
            Text("So viele Minuten vor Beginn möchten Sie ankommen; die Push-Nachricht „Zeit loszufahren“ kommt entsprechend früher.")
        }
    }
}

private struct GeoSettings: View {
    @Environment(Repo.self) private var repo
    @Environment(\.scenePhase) private var phase
    @State private var on = false
    @State private var always = false

    var body: some View {
        Toggle("Am Terminort automatisch einchecken", isOn: $on)
            .onChange(of: on) { _, v in
                repo.store.geofence = v
                if v { Location.shared.askAlways() }
                Background.replan()
            }
            .onAppear { on = repo.store.geofence }
        if on && !always {
            Text("Dafür braucht die App den Standort „Immer“.").font(.footnote).foregroundStyle(.orange)
            Button("iOS-Einstellungen öffnen") { Open.url(UIApplication.openSettingsURLString) }
        }
        Muted("Nur rund um eigene, bestätigte Termine; laufend geortet wird erst in der Nähe des Terminorts. Nach dem Verlassen des Einsatzorts fragt die App, ob Sie auschecken möchten. Übertragen wird der Standort nur beim Ein- und Auschecken.")
            .task(id: phase) { always = Location.mayWatch }
    }
}

private struct LiveSettings: View {
    let minutes: Int
    @Environment(\.scenePhase) private var phase
    @State private var may = true

    var body: some View {
        Muted("Ab \(minutes) Minuten vor Terminbeginn ist Ihre Anfahrt auf Kundenseite sichtbar – bis Sie einchecken. cs.ERP legt fest, ob das eingeschaltet ist.")
        if !may {
            Text("Dafür braucht die App den Standort „Immer“.").font(.footnote).foregroundStyle(.orange)
            Button("Standort freigeben") { Location.shared.askAlways() }
        }
        EmptyView().task(id: phase) { may = Location.mayWatch }
    }
}

/// Einstellungen der Person: Mobilnummer, Puffer fürs Losfahren
struct ProfileSettings: View {
    let s: Session
    var body: some View {
        MobileNumber(current: s.user.str("mobile"))
        if let d = s.boot.obj("departure") { DepartBuffer(current: d.int("buffer", 10)) }
    }
}

/// Einstellungen mit Standort: automatisches Einchecken, Live-Anfahrt
struct VisitSettings: View {
    let s: Session
    var body: some View {
        if s.geofence != nil { Section("Automatisch einchecken") { GeoSettings() } }
        if s.softphone || Phone.on { PhoneSettings() }
        if let t = s.tracking { Section("Live-Anfahrt für Kund:innen") { LiveSettings(minutes: t.int("minutes_before", 15)) } }
    }
}
