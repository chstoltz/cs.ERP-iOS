import AppIntents
import Foundation

/**
 Kurzbefehle, Siri, Action-Button, Kontrollzentrum (iOS 18), interaktives Widget und Live-Aktivität. Die Absichten liegen in App und
 Widget-Erweiterung; als `LiveActivityIntent` laufen sie immer im Prozess der App (die Erweiterung hat keinen Zugang) – dort setzt
 `IntentRunner.handler` die eigentliche Arbeit.
 */
enum IntentRunner {
    enum Action: Sendable { case next, checkIn, late(Int), checkOut }
    /// Antwort als Satz für Siri bzw. die Mitteilung
    nonisolated(unsafe) static var handler: (@Sendable (Action) async -> String)?

    static func run(_ a: Action) async -> String {
        guard let handler else { return "Bitte cs.ERP MA einmal öffnen." }
        return await handler(a)
    }
}

struct NextVisitIntent: AppIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Nächster Einsatz"
    static let description = IntentDescription("Sagt, wann und wo der nächste eigene Einsatz ist.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: await IntentRunner.run(.next)))
    }
}

struct CheckInIntent: AppIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Einchecken"
    static let description = IntentDescription("Beim nächsten eigenen Termin von heute einchecken.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: await IntentRunner.run(.checkIn)))
    }
}

struct LateIntent: AppIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Ich verspäte mich"
    static let description = IntentDescription("Meldet der Kundenseite des nächsten Termins die Verspätung.")

    @Parameter(title: "Minuten", default: 15, inclusiveRange: (5, 120))
    var minutes: Int

    init() {}
    init(minutes: Int) { self.minutes = minutes }

    static var parameterSummary: some ParameterSummary { Summary("Um \(\.$minutes) Minuten verspätet") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: await IntentRunner.run(.late(minutes))))
    }
}
