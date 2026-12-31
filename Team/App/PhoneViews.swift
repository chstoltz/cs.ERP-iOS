import SwiftUI
import CsKit

// Eigene Datei ohne linphonesw: dessen „Content“ verdeckt das von SwiftUI

/// Gespräch in der App; klingelnde Anrufe zeigt iOS.
struct PhoneScreen: View {
    @State private var phone = Phone.shared
    @State private var keys = false
    @State private var ask: Ask?
    @State private var typed = ""
    @State private var mayTape = false
    @State private var consent: UUID?                                           // Anruf, für den nach der Einwilligung gefragt wird
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            HStack { Spacer(); Button("Verkleinern", systemImage: "chevron.down") { phone.shown = false }.labelStyle(.iconOnly).font(.title3) }
            if let t = phone.talk {
                let both = phone.talks.filter(\.talking).count == 2
                ForEach(phone.talks.filter { $0.id != t.id }) { o in other(o) }
                Spacer()
                if !keys { Image(systemName: t.conference ? "person.3.fill" : "phone.fill").font(.system(size: 34)).foregroundStyle(.tint).frame(width: 92, height: 92).background(.tint.opacity(0.15), in: Circle()).accessibilityHidden(true) }
                Text(t.title).font(.title.weight(.semibold)).multilineTextAlignment(.center)
                if !t.name.isEmpty { Text(t.number).foregroundStyle(.secondary) }
                CallStatus(t: t).foregroundStyle(.secondary)
                if let since = t.recording {
                    HStack(spacing: 6) { Image(systemName: "record.circle"); Text("Aufnahme läuft ·"); Text(since, style: .timer).fixedSize().monospacedDigit() }.font(.subheadline).foregroundStyle(.red)
                }
                Spacer()
                if keys {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(76)), count: 3), spacing: 10) {
                        ForEach(["1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"], id: \.self) { k in
                            Button { phone.tone(k) } label: { Text(k).font(.title2).frame(width: 60, height: 60).background(.quaternary, in: Circle()) }.buttonStyle(.plain).accessibilityLabel("Taste \(k)")
                        }
                    }
                }
                HStack(alignment: .top, spacing: 22) {
                    round("Stumm", "mic.slash.fill", t.muted) { phone.mute(!t.muted) }
                    if !t.conference {
                        if both { round("Wechseln", "arrow.left.arrow.right") { phone.hold(false, phone.talks.first { $0.phase == .held && $0.id != t.id }?.id ?? t.id) } }
                        else { round("Halten", "pause.fill", t.phase == .held) { phone.hold(t.phase != .held) } }
                    }
                    round("Tasten", "circle.grid.3x3.fill", keys) { keys.toggle() }
                    round("Lautsprecher", "speaker.wave.2.fill", t.speaker) { phone.speaker(!t.speaker) }
                }.disabled(!t.talking)
                if !keys && t.talking {
                    HStack(alignment: .top, spacing: 40) {
                        if both {
                            round(t.conference ? "Konferenz beenden" : "Konferenz", "person.3.fill", t.conference) { phone.conference(!t.conference) }
                            round("Beide verbinden", "arrow.triangle.merge") { phone.joinOthers() }
                        } else if phone.talks.count == 1 {
                            round("Verbinden", "arrowshape.turn.up.right.fill") { ask = .transfer }
                            round("Rückfrage", "person.fill.badge.plus") { ask = .consult }
                        }
                        if mayTape && (t.recording != nil || t.phase == .active) {
                            round(t.recording != nil ? "Aufnahme beenden" : "Aufnehmen", t.recording != nil ? "stop.fill" : "record.circle", t.recording != nil) {
                                if t.recording != nil { phone.tape(t.id, false) } else { consent = t.id }
                            }.disabled(t.recordingBusy)
                        }
                    }
                }
                Button { phone.hangUp(t.id) } label: { Image(systemName: "phone.down.fill").font(.title).foregroundStyle(.white).frame(width: 72, height: 72).background(.red, in: Circle()) }
                    .accessibilityLabel("Auflegen").padding(.top, 10)
                if !t.url.isEmpty { Button(t.name.isEmpty ? "Nummer suchen" : "Eintrag öffnen") { phone.shown = false; Nav.shared.open(t.url) } }
            }
            Spacer()
        }
        .padding()
        .onChange(of: phone.talk == nil) { _, gone in if gone { dismiss() } }
        .onChange(of: phone.talks.filter(\.talking).isEmpty) { _, none in if none { ask = nil } }
        .task(id: phone.talks.contains(where: \.talking)) { if phone.talks.contains(where: \.talking) { mayTape = await Phone.mayTape() } }
        .alert("Gespräch aufnehmen?", isPresented: Binding(get: { consent != nil }, set: { if !$0 { consent = nil } }), presenting: consent) { id in
            Button("Ja, aufnehmen") { phone.tape(id, true) }
            Button("Abbrechen", role: .cancel) {}
        } message: { _ in Text("Haben alle am Gespräch zugestimmt, dass es aufgenommen wird? Ohne Zustimmung ist das Aufnehmen strafbar.") }
        .sheet(item: $ask) { a in
            NavigationStack {
                List {
                    Muted(a == .transfer ? "\(phone.talk?.title ?? "Das Gespräch") wird sofort übergeben." : "\(phone.talk?.title ?? "Das Gespräch") wird gehalten.")
                    Dialer(typed: $typed, label: a == .transfer ? "Weiterverbinden" : "Anrufen") { number, name in
                        if a == .transfer { phone.transfer(number) } else { phone.dial(number, name: name) }
                        typed = ""; ask = nil
                    }
                }
                .navigationTitle(a == .transfer ? "Weiterverbinden" : "Rückfrage").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { ask = nil } } }
            }
        }
    }

    private enum Ask: String, Identifiable { case transfer, consult; var id: String { rawValue } }

    /// Das andere Gespräch: ein Tipp wechselt
    private func other(_ o: Phone.Talk) -> some View {
        HStack(spacing: 12) {
            Button { if o.phase == .held { phone.hold(false, o.id) } } label: {
                HStack(spacing: 12) {
                    Image(systemName: o.conference ? "person.3.fill" : "pause.fill").foregroundStyle(.tint)
                    VStack(alignment: .leading) { Text(o.title).font(.headline).lineLimit(1); CallStatus(t: o).font(.footnote) }
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button { phone.hangUp(o.id) } label: { Image(systemName: "phone.down.fill").foregroundStyle(.red) }.accessibilityLabel("Dieses Gespräch auflegen")
        }.padding().background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
    }

    private func round(_ label: String, _ icon: String, _ on: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title3).foregroundStyle(on ? Color.white : .primary).frame(width: 60, height: 60).background(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: Circle())
                Text(label).font(.caption2).multilineTextAlignment(.center)
            }
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct CallStatus: View {
    let t: Phone.Talk
    var body: some View {
        HStack(spacing: 6) {
            switch t.transfer {
            case .running: Text("wird weiterverbunden …")
            case .failed: Text("Weiterverbinden nicht möglich ·")
            case .none: if t.conference { Text("Konferenz ·") } else if t.phase == .held { Text("Gehalten ·") }
            }
            if t.transfer != .running {
                if let since = t.since { Text(since, style: .timer).fixedSize() } else { Text(t.phase == .calling ? "Wird angerufen …" : t.phase == .ringing ? "Eingehender Anruf" : "Verbinde …") }
            }
        }.monospacedDigit()
    }
}

/// Ansicht über der App und, wenn verkleinert, eine Leiste zum Zurückkehren
struct PhoneLayer: ViewModifier {
    @State private var phone = Phone.shared

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if let t = phone.talk, !phone.shown, t.since != nil {
                    Button { phone.shown = true } label: {
                        HStack { Image(systemName: "phone.fill"); Text(t.title).lineLimit(1); Spacer(); if let s = t.since { Text(s, style: .timer).monospacedDigit() } }
                            .font(.subheadline.weight(.medium)).foregroundStyle(.white).padding(.horizontal).padding(.vertical, 8).background(.green)
                    }.buttonStyle(.plain).accessibilityLabel("Zurück zum Gespräch mit \(t.title)")
                }
            }
            .fullScreenCover(isPresented: Binding(get: { phone.shown && phone.talk != nil }, set: { phone.shown = $0 })) { PhoneScreen() }
    }
}

struct PhoneSettings: View {
    @State private var phone = Phone.shared
    @State private var on = Phone.on
    @State private var busy = false

    var body: some View {
        Section {
            Toggle("Mit meiner Nebenstelle telefonieren", isOn: Binding(get: { on }, set: { want in
                on = want
                perform($busy) {
                    if want { do { try await phone.enable() } catch { on = false; throw error } } else { await phone.disable() }
                }
            })).disabled(busy)
        } header: { Text("Telefonieren") } footer: {
            switch (on, phone.line) {
            case (false, _): Text("Dieses Gerät klingelt mit und wählt über die Telefonanlage der Firma.")
            case (_, .ready): Text("Angemeldet als Nebenstelle \(phone.number). 110 und 112 wählt immer das Telefon selbst.")
            case (_, .failed): Text(phone.trouble.isEmpty ? "cs.ERP lehnt die Anmeldung zum Telefonieren ab." : phone.trouble)
            default: Text("Wird angemeldet …")
            }
        }
    }
}
