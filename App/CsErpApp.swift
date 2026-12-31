import SwiftUI
import UserNotifications
import CsKit

@main
struct CsErpApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase
    @State private var refreshed = Date.distantPast

    var body: some Scene {
        WindowGroup {
            Root()
                .environment(Repo.shared)
                .environment(Nav.shared)
                // Widget und Live-Aktivität (erpelfruit:///termine/ID, ?auschecken; Kund:innen erpelportal:///termine/ID)
                .onOpenURL { url in
                    guard url.scheme == AppIds.scheme, Repo.shared.session != nil else { return }
                    Nav.shared.open(url.path + (url.query.map { "?" + $0 } ?? ""))
                }
                .productActivities()
        }
        .onChange(of: phase) { _, now in
            guard now == .active, Repo.shared.signedIn, Date().timeIntervalSince(refreshed) > 30 else { return }
            refreshed = Date()
            Task { await Background.sync() }
        }
        #if !KUNDEN
        .commands { CsErpCommands() }
        #endif

        #if !KUNDEN
        // iPad: Termin oder Ticket in einem eigenen Fenster (Kontextmenü „In neuem Fenster öffnen“)
        WindowGroup(AppIds.name, id: "eintrag", for: Screen.self) { $screen in
            NavigationStack {
                if let screen { ScreenContent(screen: screen).navigationDestination(for: Screen.self) { ScreenContent(screen: $0) } }
            }
            .environment(Repo.shared)
            .environment(Nav.shared)
        }
        #endif
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        MainActor.assumeIsolated { Background.launch() }          // Hintergrundaufgaben müssen vor Ende des Starts registriert sein
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in await Push.registered(token) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}

    /// Stille Nachricht (content-available): kurz im Hintergrund arbeiten
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler done: @escaping (UIBackgroundFetchResult) -> Void) {
        let reason = userInfo["wake"] as? String ?? ""
        Task { @MainActor in done(await Push.wake(reason) ? .newData : .noData) }
    }

    /// Auch bei offener App anzeigen
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// Antippen: an die passende Stelle springen
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let url = info["url"] as? String ?? ""
        // Pushes von cs.ERP tragen nur die Adresse (/termine/ID)
        let id = info["id"] as? Int ?? Int(url.split(separator: "?").first?.split(separator: "/").last ?? "") ?? 0
        let leftAt = Time.parse(info["left_at"] as? String ?? "")
        let action = response.actionIdentifier
        let notes = (response as? UNTextInputNotificationResponse)?.userText ?? ""
        // Bis zum Ende warten: aus einer Mitteilung heraus läuft die App sonst nur kurz im Hintergrund
        await Self.handle(action: action, id: id, url: url, notes: notes, leftAt: leftAt)
    }

    @MainActor
    private static func handle(action: String, id: Int, url: String, notes: String, leftAt: Date?) async {
        guard Repo.shared.session != nil, !(await Product.handle(action: action, id: id, url: url, notes: notes, leftAt: leftAt)) else { return }
        if !url.isEmpty { Nav.shared.open(url) }
    }
}

/// Reiter der App; welche es gibt, legt `Product.tabs` fest.
struct AppTab: Identifiable {
    let key: String
    let label: String
    let icon: String
    let content: AnyView
    /// iPad: Liste links, Eintrag rechts; false = eine Spalte (Reiter ohne eigene Einträge, rechts bliebe es leer)
    var split = true
    var id: String { key }
}

struct Root: View {
    @Environment(Repo.self) private var repo
    @Environment(Nav.self) private var nav
    @State private var toast = Toast.shared
    @State private var lock = AppLock.shared
    @Environment(\.scenePhase) private var phase
    @AppStorage("theme") private var theme = "auto"
    @Environment(\.horizontalSizeClass) private var size
    /// Breit genug für drei Spalten; im Hochformat blendet iOS sonst die Liste aus
    @State private var wide = false
    @State private var columns = NavigationSplitViewVisibility.all

    var body: some View {
        Group {
            if let s = repo.session {
                signedIn(s)
            } else {
                NavigationStack { Setup() }
            }
        }
        .overlay(alignment: .bottom) {
            if let text = toast.text {
                Text(text).padding(.horizontal, 16).padding(.vertical, 12)
                    .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.bottom, 70).padding(.horizontal, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onTapGesture { toast.text = nil }
            }
        }
        .overlay { if lock.locked && repo.session != nil { LockView() } }
        .onChange(of: phase) { _, now in
            if now == .background { lock.background() } else if now == .active { lock.foreground() }
        }
        .animation(.easeInOut(duration: 0.2), value: toast.text)
        .preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
    }

    @ViewBuilder private func signedIn(_ s: Session) -> some View {
        let list = Product.tabs(s)
        TabView(selection: Binding(get: { list.contains { $0.key == nav.tab } ? nav.tab : list[0].key }, set: { nav.tab = $0 })) {
            ForEach(list) { t in
                Group {
                    if size == .regular && wide && t.key == "kunden" {
                        // iPad: Kund:innen dreispaltig – Liste, gewählte Kund:in, geöffneter Eintrag (Ticket, Asset, Beleg …)
                        NavigationSplitView(columnVisibility: $columns) {
                            t.content.environment(\.sidebarTab, t.key).sidebarLook()
                        } content: {
                            NavigationStack {
                                if let first = nav.paths[t.key]?.first { ScreenContent(screen: first).environment(\.contentTab, t.key) }
                                else { ContentUnavailableView("Links eine Kund:in wählen", systemImage: t.icon) }
                            }
                        } detail: {
                            NavigationStack(path: nav.detailPath(t.key)) {
                                ContentUnavailableView("Eintrag wählen", systemImage: "doc.text.magnifyingglass")
                                    .navigationDestination(for: Screen.self) { ScreenContent(screen: $0) }
                            }
                        }
                        .navigationSplitViewStyle(.balanced)
                    } else if size == .regular && t.split {
                        // iPad: links die Liste des Reiters, rechts der geöffnete Eintrag
                        NavigationSplitView {
                            t.content.environment(\.sidebarTab, t.key).sidebarLook()     // Links öffnen rechts (NavLink)
                        } detail: {
                            NavigationStack(path: nav.path(t.key)) {
                                ContentUnavailableView("Links einen Eintrag wählen", systemImage: t.icon)
                                    .navigationDestination(for: Screen.self) { ScreenContent(screen: $0) }
                            }
                        }
                        .navigationSplitViewStyle(.balanced)
                    } else {
                        NavigationStack(path: nav.path(t.key)) {
                            t.content.readable().navigationDestination(for: Screen.self) { ScreenContent(screen: $0).readable() }
                        }
                    }
                }
                .tabItem { Label(t.label, systemImage: t.icon) }
                .tag(t.key)
            }
        }
        .background { KeyboardShortcuts(tabs: list.map(\.key)) }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 1000 } action: { wide = $0 }
        .onChange(of: size == .regular && wide && list.contains { $0.key == "kunden" }, initial: true) { _, three in nav.columns(three: three) }
        .task { await Notifier.askOnce() }
        // Nach der Ersteinrichtung ist noch kein Reiter gewählt: sonst landen Sprünge („Einrichten“) im Nichts
        .task(id: list.map(\.key)) { if !list.contains(where: { $0.key == nav.tab }) { nav.tab = list[0].key } }
    }
}

/// Einspaltige Listen am iPad auf Lesebreite in der Mitte; am iPhone unverändert.
private struct Readable: ViewModifier {
    @State private var margin: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .contentMargins(.horizontal, margin > 0 ? margin : nil, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { max(0, ($0.size.width - 760) / 2) } action: { margin = $0 }
    }
}

extension View {
    func readable() -> some View { modifier(Readable()) }

    /// Seitenleiste am iPad: derselbe helle Grund bis zum oberen Rand, egal ob die Liste gescrollt ist oder der Reiter gewechselt wurde
    /// (sonst wechselte die Leiste oben zwischen eigenem und durchsichtigem Hintergrund).
    func sidebarLook() -> some View {
        scrollContentBackground(.hidden)
            .background(Color(uiColor: .secondarySystemBackground).ignoresSafeArea())
            .toolbarBackground(Color(uiColor: .secondarySystemBackground), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }
}

/// Tastenkürzel am iPad mit Tastatur: ⌘1–5 Reiter, ⌘F Suche, ⌘R neu laden, ⌘N neu (je Reiter), Pfeile auf/ab in der Seitenleiste.
struct KeyboardShortcuts: View {
    let tabs: [String]
    @Environment(Nav.self) private var nav

    var body: some View {
        ZStack {
            ForEach(Array(tabs.prefix(5).enumerated()), id: \.offset) { i, key in
                Button("Reiter \(i + 1)") { nav.select(key) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            if let search = Product.search { Button("Suchen") { nav.go(search) }.keyboardShortcut("f", modifiers: .command) }
            Button("Neu laden") { Task { await Background.sync() } }.keyboardShortcut("r", modifiers: .command)
            Button("Neu") { Product.newItem() }.keyboardShortcut("n", modifiers: .command)
            Button("Nächster Eintrag") { nav.step(1) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("Voriger Eintrag") { nav.step(-1) }.keyboardShortcut(.upArrow, modifiers: [])
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

}
