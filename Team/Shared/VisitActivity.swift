#if canImport(ActivityKit)
import ActivityKit
import Foundation

/// Live-Aktivität „Einsatz“: vor dem Termin die Zeit bis zum Beginn, danach die Dauer seit dem Einchecken (App und Widget-Erweiterung).
struct VisitAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// vorher | laeuft
        var phase: String
        var start: Date?
        var checkin: Date?
        /// Neue Ankunft nach „Ich verspäte mich“
        var eta: Date?
        var depart: Date?
    }

    var id: Int
    var customer: String
    var subject: String
    var place: String
}
#endif
