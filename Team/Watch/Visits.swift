import SwiftUI
import CsKit

/// Startseite der Uhr; die andere App hat ihre eigene.
struct WatchHome: View {
    static let role = WatchSnapshot.Role.staff
    var body: some View { StaffList() }
}

struct StaffList: View {
    @Environment(Phone.self) private var phone

    var body: some View {
        TimelineView(.everyMinute) { t in
            let groups = Assignments.groups(phone.snapshot.items, now: t.date)
            List {
                // Arbeitszeit am Handgelenk: Dauer des laufenden Einsatzes
                if let a = phone.snapshot.running, let since = a.time("checkin_at") {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(since, style: .timer).font(.title2.monospacedDigit().weight(.semibold)).foregroundStyle(.green)
                        Text(a.title).font(.footnote).lineLimit(2)
                    }
                    .listRowBackground(Color.green.opacity(0.15).clipShape(RoundedRectangle(cornerRadius: 10)))
                }
                if groups.isEmpty { Text("Heute und morgen keine eigenen Termine.").foregroundStyle(.secondary) }
                ForEach(groups, id: \.0) { g in
                    Section(g.0) {
                        ForEach(g.1, id: \.rowId) { a in
                            NavigationLink { VisitScreen(id: a.int("id")) } label: { VisitRow(a: a) }
                        }
                    }
                }
                Section { StatusFooter() }
                // Dienstwagen: eigener Punkt am Ende der Liste, über „Uhr abmelden“
                if let v = phone.snapshot.vehicle {
                    Section {
                        NavigationLink { VehicleStatus() } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text("Dienstwagen")
                                    if v["soc"] != .null { Text("\(v.int("soc")) %" + (v.bool("laedt") ? " · lädt" : "")).font(.footnote).foregroundStyle(.secondary) }
                                }
                            } icon: { Image(systemName: v.bool("laedt") ? "bolt.car" : "car") }
                        }
                    }
                }
                Section { SignOutButton() }
            }
        }
        .navigationTitle("Einsatz")
        .refreshable { await phone.refresh() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await phone.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(phone.busy || (!phone.direct && !phone.reachable))
            }
        }
    }
}

struct VisitRow: View {
    let a: JSON

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if a.running { Image(systemName: "play.circle.fill").foregroundStyle(.green) }
                Text(a.running ? "seit \(Fmt.time(a.time("checkin_at")))" : Fmt.time(a.time("start")))
                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                if a.bool("pending") { Image(systemName: "arrow.up.circle").font(.footnote).foregroundStyle(.orange) }
            }
            Text(a.str("customer_name").isEmpty ? a.str("subject") : a.str("customer_name")).font(.headline).lineLimit(2)
            if !a.str("customer_name").isEmpty && !a.str("subject").isEmpty {
                Text(a.str("subject")).font(.footnote).lineLimit(2)
            }
        }
    }
}

struct VisitScreen: View {
    let id: Int
    @Environment(Phone.self) private var phone
    @State private var checkout = false

    var body: some View {
        if let a = phone.snapshot.item(id) {
            ScrollView { details(a) }
                .navigationTitle(Fmt.time(a.time("start")))
                .overlay { if phone.busy { ProgressView() } }
                .sheet(isPresented: $checkout) { CheckoutSheet(a: a) }
        } else {
            Text("Der Termin ist nicht mehr in der Übersicht.").foregroundStyle(.secondary)
        }
    }

    private func details(_ a: JSON) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Fmt.day(a.time("start") ?? Date()) + ", " + Fmt.range(a.time("start"), a.time("end")))
                .font(.footnote).foregroundStyle(.secondary)
            if !a.str("customer_name").isEmpty { Text(a.str("customer_name")).font(.headline) }
            if !a.str("subject").isEmpty { Text(a.str("subject")) }
            if !a.str("location").isEmpty && a.str("kind") == "onsite" {
                Label(a.str("location"), systemImage: "mappin").font(.footnote)
            }
            state(a)
            actions(a)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(phone.busy)
    }

    @ViewBuilder
    private func state(_ a: JSON) -> some View {
        if a.running {
            Label("Eingecheckt um \(Fmt.time(a.time("checkin_at")))", systemImage: "play.circle.fill").font(.footnote).foregroundStyle(.green)
        } else if a.str("status") == "done" {
            Label("Erledigt", systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.secondary)
        }
        if a.bool("pending") {
            Label("Noch nicht gesendet", systemImage: "arrow.up.circle").font(.footnote).foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private func actions(_ a: JSON) -> some View {
        let write = phone.snapshot.write
        if write && Assignments.canCheckIn(a) {
            Button { Task { await phone.send(WatchRequest(.checkIn, id: id)) } } label: { Label("Einchecken", systemImage: "play.fill") }
                .tint(.accentColor)
                .doubleTap()
        }
        if write && Assignments.canCheckOut(a) {
            Button { checkout = true } label: { Label("Auschecken", systemImage: "stop.fill") }
                .tint(.green)
                .doubleTap()
        }
        if write && a.str("status") == "confirmed" && a.str("checkin_at").isEmpty, let start = a.time("start"), Time.calendar.isDateInToday(start) {
            Text("Ich verspäte mich").font(.footnote).foregroundStyle(.secondary).padding(.top, 4)
            HStack {
                ForEach([10, 15, 30], id: \.self) { m in
                    Button("\(m)") { Task { await phone.send(WatchRequest(.late, id: id, minutes: m)) } }
                        .tint(.orange)
                        .accessibilityLabel("\(m) Minuten später")
                }
            }
            if let eta = a.time("delay_eta") { Text("Neue Ankunft ca. \(Fmt.time(eta)) Uhr").font(.footnote).foregroundStyle(.orange) }
        }
        if !a.departText.isEmpty { Label(a.departText, systemImage: "car.side").font(.footnote) }
        if write && Assignments.canUndo(a) {
            Button { Task { await phone.send(WatchRequest(.undo, id: id)) } } label: { Label("Rückgängig", systemImage: "xmark") }
        }
        let number = a.str("customer_phone").filter { $0.isNumber || $0 == "+" }
        if !number.isEmpty, let url = URL(string: "tel:\(number)") {
            Link(destination: url) { Label("Anrufen", systemImage: "phone") }
        }
    }
}

struct CheckoutSheet: View {
    let a: JSON
    @Environment(Phone.self) private var phone
    @Environment(\.dismiss) private var dismiss
    @State private var notes = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(a.title).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                // Sprechen statt tippen: das Eingabefeld der Uhr bietet Diktat, die Notiz kommt als Text an
                if notes.isEmpty {
                    TextFieldLink(prompt: Text("Was wurde erledigt?")) {
                        Label("Notiz sprechen", systemImage: "mic.fill").frame(maxWidth: .infinity)
                    } onSubmit: { notes = $0 }
                } else {
                    Text(notes).font(.body)
                    TextFieldLink(prompt: Text("Was wurde erledigt?")) {
                        Label("Neu sprechen", systemImage: "mic")
                    } onSubmit: { notes = $0 }
                    .font(.footnote)
                }
                Button {
                    Task {
                        if await phone.send(WatchRequest(.checkOut, id: a.int("id"), notes: notes)) { dismiss() }
                    }
                } label: { Label(notes.isEmpty ? "Ohne Notiz auschecken" : "Auschecken", systemImage: "stop.fill") }
                    .tint(.green)
                    .disabled(phone.busy)
            }
        }
        .navigationTitle("Auschecken")
    }
}

extension View {
    /// Doppeltipp mit Daumen und Zeigefinger (watchOS 11) löst die Hauptaktion aus.
    @ViewBuilder func doubleTap() -> some View {
        if #available(watchOS 11.0, *) { handGestureShortcut(.primaryAction) } else { self }
    }
}

/// Status des Dienstwagens: Ladestand, Reichweite, Laden, Klima – ohne Standort und Kennzeichen.
struct VehicleStatus: View {
    @Environment(Phone.self) private var phone

    var body: some View {
        let v = phone.snapshot.vehicle ?? [:]
        List {
            if v["soc"] != .null {
                Gauge(value: Double(v.int("soc")), in: 0...100) { Text("Akku") } currentValueLabel: { Text("\(v.int("soc"))") }
                    .gaugeStyle(.accessoryCircular)
                    .tint(v.int("soc") >= 50 ? .green : v.int("soc") >= 20 ? .yellow : .red)
                    .frame(maxWidth: .infinity)
            }
            if v["reichweite_km"] != .null { LabeledContent("Reichweite", value: "\(v.int("reichweite_km")) km") }
            if v.bool("laedt") {
                LabeledContent("Laden", value: v["ladeleistung_kw"] != .null ? "\(Int(v.dbl("ladeleistung_kw") ?? 0)) kW" : "läuft")
                if v["restzeit_min"] != .null { LabeledContent("Noch", value: Fmt.minutes(v.int("restzeit_min"))) }
            } else if v["eingesteckt"] != .null {
                LabeledContent("Kabel", value: v.bool("eingesteckt") ? "eingesteckt" : "nicht eingesteckt")
            }
            LabeledContent("Klima", value: v.bool("klima") ? "läuft" : "aus")
            if v["innen_c"] != .null { LabeledContent("Innen", value: "\(Int(v.dbl("innen_c") ?? 0)) °C") }
            if v["aussen_c"] != .null { LabeledContent("Außen", value: "\(Int(v.dbl("aussen_c") ?? 0)) °C") }
            if v["verriegelt"] != .null { LabeledContent("Türen", value: v.bool("verriegelt") ? "verriegelt" : "offen") }
            if !v.str("error_text").isEmpty || !v.str("fehler").isEmpty { Text(v.str("error_text").isEmpty ? v.str("fehler") : v.str("error_text")).font(.footnote).foregroundStyle(.orange) }
            if let t = v.time("abgerufen") { Text("Stand \(Fmt.stamp(t))").font(.footnote).foregroundStyle(.secondary) }
            if phone.direct {
                Section {
                    if v.obj("funktionen")?.bool("klima") == true {
                        Button(v.bool("klima") ? "Klima aus" : "Klima an", systemImage: "fan") { Task { await phone.vehicle(v.bool("klima") ? "klima_stopp" : "klima_start") } }
                    }
                    if v.obj("funktionen")?.bool("laden") == true && v.bool("eingesteckt") {
                        Button(v.bool("laedt") ? "Laden beenden" : "Laden starten", systemImage: "bolt") { Task { await phone.vehicle(v.bool("laedt") ? "laden_stopp" : "laden_start") } }
                    }
                }
            }
        }
        .navigationTitle([v.str("modell")].first { !$0.isEmpty } ?? "Dienstwagen")
        .refreshable { await phone.refresh() }
    }
}
