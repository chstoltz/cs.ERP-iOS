import AppIntents
import UserNotifications

// Eigene Datei ohne TipKit: Dort heißt ein Makro ebenfalls @Parameter.

/// Fokus-Filter: im Fokus „Arbeit“ z. B. nur eigene Termine zeigen; im privaten Fokus die App-Kennzahl am Symbol ausblenden.
struct ErpelFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "cs.ERP MA"
    static let description: IntentDescription? = IntentDescription("Welche Termine die App in diesem Fokus zuerst zeigt.")

    @Parameter(title: "Nur eigene Termine", default: false)
    var mine: Bool

    @Parameter(title: "Keine Zahl am App-Symbol", default: false)
    var quiet: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: mine ? "Nur eigene Termine" : "Alle Termine", subtitle: quiet ? "ohne Zahl am Symbol" : nil)
    }

    var appContext: FocusFilterAppContext { FocusFilterAppContext(notificationFilterPredicate: nil) }

    func perform() async throws -> some IntentResult {
        FocusSettings.appointmentFilter = mine ? "meine" : "alle"
        FocusSettings.quiet = quiet
        if quiet { try? await UNUserNotificationCenter.current().setBadgeCount(0) }
        return .result()
    }
}

enum FocusSettings {
    private static let d = UserDefaults.standard
    static var appointmentFilter: String {
        get { d.string(forKey: "fokus_termine") ?? "alle" }
        set { d.set(newValue, forKey: "fokus_termine") }
    }
    static var quiet: Bool {
        get { d.bool(forKey: "fokus_ruhig") }
        set { d.set(newValue, forKey: "fokus_ruhig") }
    }
}
