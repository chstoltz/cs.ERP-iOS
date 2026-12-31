import SwiftUI
import QuickLook
import CsKit

extension JSON {
    var rowId: Int { int("id") }
}

// MARK: Navigation

/// Reiter, dessen Liste gerade links in der iPad-Seitenleiste steht (nil = keine Seitenleiste, z. B. iPhone oder Detailspalte).
private struct SidebarTabKey: EnvironmentKey { static let defaultValue: String? = nil }
/// Mittlere Spalte der dreispaltigen Ansicht (Kund:innen am iPad): Links öffnen rechts in der Detailspalte.
private struct ContentTabKey: EnvironmentKey { static let defaultValue: String? = nil }
extension EnvironmentValues {
    var sidebarTab: String? {
        get { self[SidebarTabKey.self] }
        set { self[SidebarTabKey.self] = newValue }
    }
    var contentTab: String? {
        get { self[ContentTabKey.self] }
        set { self[ContentTabKey.self] = newValue }
    }
}

/// Link auf einen Bildschirm. Am iPad in der Seitenleiste öffnet er den Eintrag rechts in der Detailspalte (deren Verlauf beginnt neu);
/// sonst wie NavigationLink(value:). Ein NavigationLink in der Seitenleiste fände das Ziel der Detailspalte nicht – rechts bliebe es leer.
struct NavLink<Content: View>: View {
    let screen: Screen
    let icon: Bool
    let content: () -> Content
    @Environment(Nav.self) private var nav
    @Environment(\.sidebarTab) private var sidebarTab
    @Environment(\.contentTab) private var contentTab

    /// icon: nur ein Symbol (Werkzeugleiste, „+“), ohne Pfeil und in der Akzentfarbe
    init(_ screen: Screen, icon: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.screen = screen
        self.icon = icon
        self.content = content
    }

    var body: some View {
        if let tab = sidebarTab {
            let selected = !icon && nav.paths[tab]?.first == screen
            Button { nav.paths[tab] = [screen] } label: {
                if icon {
                    content()
                } else {
                    HStack {
                        content().frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.5))
                    }
                    .contentShape(Rectangle())
                    .foregroundStyle(.primary)
                }
            }
            .hoverEffect(.highlight)
            // Gewählter Eintrag in der Seitenleiste: farbig hinterlegt wie in Mail und Dateien
            .listRowBackground(selected ? Color.accentColor.opacity(0.16) : nil)
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else if let tab = contentTab {
            Button { nav.details[tab] = [screen] } label: {
                if icon { content() } else {
                    HStack {
                        content().frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                    .foregroundStyle(.primary)
                }
            }
            .hoverEffect(.highlight)
        } else {
            NavigationLink(value: screen, label: content)
        }
    }
}

/// Reiter und Verlauf je Reiter.
@MainActor @Observable
final class Nav {
    static let shared = Nav()
    var tab = ""
    var paths: [String: [Screen]] = [:]
    /// Detailspalte der dreispaltigen Ansicht (rechts neben der gewählten Kund:in)
    var details: [String: [Screen]] = [:]
    /// Einträge, die links in der Seitenleiste stehen, in ihrer Reihenfolge (Pfeiltasten am iPad)
    var visible: [String: [Screen]] = [:]
    /// Am iPad: dreispaltige Kundenansicht aktiv
    var threeColumns = false

    func go(_ s: Screen) {
        if threeColumns && tab == "kunden" && !(paths[tab] ?? []).isEmpty && s.startsColumn { paths[tab] = [s]; details[tab] = []; return }
        if threeColumns && tab == "kunden" && !(paths[tab] ?? []).isEmpty { details[tab, default: []].append(s); return }
        paths[tab, default: []].append(s)
    }
    func back() {
        if threeColumns && tab == "kunden" && !(details[tab] ?? []).isEmpty { _ = details[tab]?.popLast(); return }
        _ = paths[tab]?.popLast()
    }

    /// Bildschirm, der gerade zu sehen ist
    var top: Screen? { threeColumns && tab == "kunden" ? details[tab]?.last ?? paths[tab]?.last : paths[tab]?.last }

    /// Wechsel zwischen zwei und drei Spalten (Drehen, Fenstergröße): Geöffnetes bleibt offen und wandert in die passende Spalte
    func columns(three: Bool) {
        guard three != threeColumns else { return }
        threeColumns = three
        let key = "kunden", open = (paths[key] ?? []) + (details[key] ?? [])
        paths[key] = three ? Array(open.prefix(1)) : open
        details[key] = three ? Array(open.dropFirst()) : []
    }

    func detailPath(_ key: String) -> Binding<[Screen]> {
        Binding(get: { self.details[key] ?? [] }, set: { self.details[key] = $0 })
    }

    /// Pfeiltasten in der Seitenleiste: nächsten bzw. vorigen Eintrag öffnen.
    func step(_ by: Int) {
        guard let list = visible[tab], !list.isEmpty else { return }
        let now = paths[tab]?.first.flatMap { list.firstIndex(of: $0) }
        let next = now.map { min(max($0 + by, 0), list.count - 1) } ?? (by > 0 ? 0 : list.count - 1)
        paths[tab] = [list[next]]
    }
    func replace(_ s: Screen) { back(); go(s) }
    func select(_ t: String) { paths[t] = []; details[t] = []; tab = t }

    func path(_ key: String) -> Binding<[Screen]> {
        Binding(get: { self.paths[key] ?? [] }, set: { self.paths[key] = $0 })
    }

    /// Adresse einer Benachrichtigung zerlegt (/termine/12?auschecken, /portal/termine?live=12); wohin sie führt, legt `open` je App fest.
    struct Address {
        let area: String
        let id: Int?
        let query: String
        var live: Int? { query.split(separator: "&").first { $0.hasPrefix("live=") }.flatMap { Int($0.dropFirst(5)) } }

        init(_ url: String) {
            let halves = url.split(separator: "?", maxSplits: 1).map(String.init)
            query = halves.count > 1 ? halves[1] : ""
            var parts = (halves.first ?? "").split(separator: "/").map(String.init)
            if parts.first == "portal" { parts.removeFirst() }
            area = parts.first ?? ""
            id = parts.count > 1 ? Int(parts[1]) : nil
        }
    }
}

// MARK: Meldungen und Aktionen

@MainActor @Observable
final class Toast {
    static let shared = Toast()
    var text: String?
    private var shown = 0

    func say(_ t: String) {
        text = t
        shown += 1
        let mine = shown
        Task { try? await Task.sleep(nanoseconds: 3_500_000_000); if mine == shown { text = nil } }
    }
}

@MainActor func say(_ text: String) { Toast.shared.say(text) }

/// Arbeit, die auch beim Verlassen der Ansicht zu Ende läuft; Fehler landen als Meldung unten.
@MainActor func perform(_ busy: Binding<Bool>? = nil, _ block: @escaping @MainActor () async throws -> Void) {
    if busy?.wrappedValue == true { return }
    busy?.wrappedValue = true
    Task { @MainActor in
        defer { busy?.wrappedValue = false }
        do { try await block() } catch is CancellationError {
        } catch { say(error.localizedDescription) }
    }
}

/// true, wenn die Änderung angekommen oder vorgemerkt ist
@MainActor @discardableResult
func report(_ sent: Sent, _ done: String) -> Bool {
    switch sent {
    case .done: Haptic.success(); say(done); return true
    case .queued: Haptic.success(); say("Ohne Netz gespeichert – wird übertragen, sobald wieder Verbindung besteht."); return true
    case .rejected(let message, _): Haptic.error(); say(message); return false
    }
}

/// Spürbare Rückmeldung für Ein-/Auschecken, Wischen und Fehler.
enum Haptic {
    @MainActor static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    @MainActor static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
    @MainActor static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
}

enum Open {
    @MainActor static func url(_ s: String, missing: String = "Kann nicht geöffnet werden.") {
        guard let u = URL(string: s) else { return say(missing) }
        UIApplication.shared.open(u) { ok in if !ok { Task { @MainActor in say(missing) } } }
    }
    static func emergency(_ number: String) -> Bool { ["110", "112", "+49110", "+49112", "0110", "0112"].contains(number.filter { "+0123456789".contains($0) }) }
    /// cs.ERP MA mit eingeschalteter Nebenstelle wählt selbst; sonst öffnet sich die Telefon-App, gewählt wird erst nach Rückfrage.
    /// Notrufe gehen immer dorthin: Nur so bekommt die Leitstelle den Standort.
    @MainActor static func dial(_ number: String, name: String = "") {
        #if !KUNDEN
        if Phone.on, !emergency(number) { return Phone.shared.dial(number, name: name) }
        #endif
        url("tel:" + number.filter { "+0123456789".contains($0) }, missing: "Auf diesem Gerät kann nicht telefoniert werden.")
    }
    @MainActor static func mail(_ address: String) { url("mailto:" + address, missing: "Keine E-Mail-App eingerichtet.") }
    @MainActor static func navigate(_ address: String) {
        url("https://maps.apple.com/?daddr=" + (address.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""))
    }
    @MainActor static func navigate(lat: Double, lon: Double, label: String) {
        url("https://maps.apple.com/?daddr=\(lat),\(lon)&q=" + (label.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""))
    }
}

// MARK: Serverdaten einer Ansicht

/// Sofort aus dem Zwischenspeicher, dann frisch vom Server (wie `Remote` in cs.ERP (Android)).
@MainActor @Observable
final class Remote {
    private(set) var path: String?
    var json: JSON?
    var at: Date?
    var loading = false
    var error: String?
    var stale = false

    init(_ path: String?) {
        self.path = path
        if let path, let (j, t) = Repo.shared.cached(path) { json = j; at = t; stale = true }
    }

    var data: JSON? { json?.obj("data") }
    var rows: [JSON] { json?.list("data") ?? [] }
    var more: Bool { json?.obj("meta")?.bool("more") ?? false }

    /// Anderer Pfad (Suche, Filter): sofort aus dem Zwischenspeicher, dann laden.
    func show(_ p: String?) async {
        if p != path {
            path = p
            json = nil
            error = nil
            if let p, let (j, t) = Repo.shared.cached(p) { json = j; at = t; stale = true }
        }
        await load()
    }

    func load() async {
        guard let path else { return }
        loading = true
        defer { loading = false }
        do {
            let fresh = try await Repo.shared.fetch(path)
            guard path == self.path else { return }                       // inzwischen andere Suche
            json = fresh
            at = Date()
            stale = false
            error = nil
        } catch let e as Offline {
            guard path == self.path else { return }
            stale = true
            error = json == nil ? e.message : nil
        } catch is CancellationError {
        } catch {
            guard path == self.path else { return }
            json = nil
            self.error = error.localizedDescription
        }
    }
}

/// Seite mit Liste, Ziehen zum Aktualisieren und Hinweis auf veraltete Daten.
struct Page<Content: View, Actions: View>: View {
    let title: String
    var remotes: [Remote] = []
    @ViewBuilder var content: () -> Content
    @ViewBuilder var actions: () -> Actions
    @Environment(Repo.self) private var repo

    var body: some View {
        List {
            if let r = remotes.first(where: { $0.error != nil }) {
                Notice(text: r.error ?? "", icon: "exclamationmark.triangle", color: .red)
            } else if let r = remotes.first(where: { $0.stale && $0.json != nil && !$0.loading }), let at = r.at {
                Label("Offline – Stand \(Fmt.stamp(at))", systemImage: "wifi.slash").font(.footnote).foregroundStyle(.orange)
            }
            content()
        }
        .navigationTitle(title)
        .toolbar { ToolbarItemGroup(placement: .primaryAction) { actions() } }
        .refreshable { await withTaskGroup(of: Void.self) { g in for r in remotes { g.addTask { await r.load() } } } }
        .task(id: repo.version) { for r in remotes { await r.load() } }
        .overlay { if remotes.contains(where: { $0.loading && $0.json == nil }) { ProgressView() } }
    }
}

extension Page where Actions == EmptyView {
    init(_ title: String, _ remotes: [Remote] = [], @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, remotes: remotes, content: content, actions: { EmptyView() })
    }
}

extension Page {
    init(_ title: String, _ remotes: [Remote] = [], @ViewBuilder content: @escaping () -> Content, @ViewBuilder actions: @escaping () -> Actions) {
        self.init(title: title, remotes: remotes, content: content, actions: actions)
    }
}

// MARK: Bausteine

struct Notice: View {
    let text: String
    var icon = "info.circle"
    var color: Color = .accentColor
    var action: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(color).font(.title3)
            VStack(alignment: .leading, spacing: 6) {
                Text(text)
                if let action, let onAction { Button(action, action: onAction).buttonStyle(.bordered) }
            }
        }
        .padding(.vertical, 4)
    }
}

struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule()).foregroundStyle(color)
    }
}

/// Bezeichnung und Wert; leere Werte entfallen.
struct Value: View {
    let label: String
    let value: String
    var action: (() -> Void)? = nil

    init(_ label: String, _ value: String, action: (() -> Void)? = nil) { self.label = label; self.value = value; self.action = action }

    var body: some View {
        if !value.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                if let action { Button(value, action: action) } else { Text(value).textSelection(.enabled) }
            }
        }
    }
}

struct Muted: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { if !text.isEmpty { Text(text).font(.subheadline).foregroundStyle(.secondary) } }
}

/// Knopf mit Ladeanzeige
struct BusyButton: View {
    let title: String
    let icon: String
    var busy = false
    var prominent = true
    var role: ButtonRole? = nil
    var tint: Color? = nil
    /// Über die ganze Breite, groß (Hauptaktion)
    var wide = false
    let action: () -> Void

    var body: some View {
        let b = Button(role: role, action: action) {
            HStack { if busy { ProgressView() } else { Image(systemName: icon) }; Text(title) }
                .frame(maxWidth: wide ? .infinity : nil)
                .fontWeight(wide ? .semibold : nil)
        }
        .disabled(busy).tint(tint)
        .controlSize(wide ? .large : .regular)
        if prominent { b.buttonStyle(.borderedProminent) } else { b.buttonStyle(.bordered) }
    }
}

/// Kachel mit Symbol über der Beschriftung (wie in der Kontakte-App); mehrere teilen sich eine Zeile gleichmäßig.
struct ActionTile: View {
    let title: String
    let icon: String
    var tint: Color = .accentColor
    /// Läuft gerade: Fortschritt statt Symbol
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                if busy { ProgressView().frame(height: 22) } else { Image(systemName: icon).font(.title3) }
                Text(title).font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(tint)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
    }
}

func statusColor(_ s: String) -> Color {
    switch s {
    case "confirmed", "done", "paid", "closed", "accepted": return .green
    case "requested", "open", "partial", "waiting", "sent": return .orange
    case "declined", "cancelled", "overdue", "rejected": return .red
    default: return .secondary
    }
}

/// Datei aus cs.ERP laden und mit QuickLook zeigen.
struct FileButton: View {
    let title: String
    let path: String
    let name: String
    @State private var busy = false
    @State private var url: URL?

    var body: some View {
        BusyButton(title: title, icon: "doc.richtext", busy: busy, prominent: false) {
            perform($busy) { url = try await Repo.shared.file(path, name: name) }
        }
        .quickLookPreview($url)
    }
}

extension View {
    /// Pfad einer `Remote` an Suche oder Filter koppeln.
    func follow(_ r: Remote, _ path: String?) -> some View {
        task(id: path ?? "") { await r.show(path) }
    }
}

/// Suchtext erst nach kurzer Pause übernehmen, damit nicht jeder Buchstabe eine Anfrage auslöst.
struct Settled: ViewModifier {
    let text: String
    @Binding var out: String
    func body(content: Content) -> some View {
        content.task(id: text) {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled { out = text.trimmingCharacters(in: .whitespaces) }
        }
    }
}

extension View {
    func settle(_ text: String, into out: Binding<String>) -> some View { modifier(Settled(text: text, out: out)) }
}

enum Url {
    static func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
}

/// Auswahlfeld aus Optionen der API
struct Select: View {
    let label: String
    let options: [JsonOption]
    @Binding var value: String
    init(_ label: String, _ options: [JsonOption], _ value: Binding<String>) { self.label = label; self.options = options; _value = value }
    var body: some View {
        Picker(label, selection: $value) {
            if !options.contains(where: { $0.value == value }) { Text(value.isEmpty ? "Bitte wählen" : value).tag(value) }
            ForEach(options, id: \.value) { Text($0.label).tag($0.value) }
        }
    }
}

/// Fehler eines Feldes (vom Server abgelehnt)
struct FieldError: View {
    let text: String?
    var body: some View { if let text, !text.isEmpty { Text(text).font(.footnote).foregroundStyle(.red) } }
}
