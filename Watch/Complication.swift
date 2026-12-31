import Foundation
import WidgetKit
import CsKit

/// Daten für Komplikationen und Smart Stack der Uhr: die nächsten Termine (ohne Kundendetails außer Name/Betreff) in den gemeinsamen Schlüsselbund; leer = nicht verbunden.
enum Complication {
    static func publish(_ s: WatchSnapshot) {
        // Die Uhr kennt ohnehin nur die eigenen Einsätze (/api/v1/einsatz) – kein Filter nach Zuständigkeit nötig
        let list = s.role == .none ? [] : NextVisit.upcoming(s.items, customer: true, userId: 0, now: Date())
        let text = s.role == .none ? "" : NextVisit.encode(list)
        guard Keychain.readShared(service: AppIds.widgetService, account: "naechste", group: AppIds.widgetGroup) != text else { return }
        Keychain.writeShared(text, service: AppIds.widgetService, account: "naechste", group: AppIds.widgetGroup)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
