import Foundation
import CsKit

/**
 Zugang für die Erweiterungen „Teilen“ und „Dateien“ (Schlüsselbund-Gruppe <Team>.it.erpel.fruit.files, nicht für das Widget):
 Server und Token der App, nur für Konten von Mitarbeiter:innen. Die App schreibt ihn bei der Anmeldung und löscht ihn beim Abmelden.
 */
enum SharedAccess {
    static let group = AppIds.team + "." + AppIds.bundle + ".files"
    private static let service = AppIds.bundle + ".files"

    struct Value: Codable, Equatable {
        var server: String
        var token: String
    }

    static func write(server: String, token: String?) {
        guard let token, !token.isEmpty, let data = try? JSONEncoder().encode(Value(server: server, token: token)) else { return clear() }
        Keychain.writeShared(String(decoding: data, as: UTF8.self), service: service, account: "zugang", group: group)
    }

    static func clear() { Keychain.writeShared("", service: service, account: "zugang", group: group) }

    static func read() -> Value? {
        guard let raw = Keychain.readShared(service: service, account: "zugang", group: group), !raw.isEmpty else { return nil }
        return try? JSONDecoder().decode(Value.self, from: Data(raw.utf8))
    }

    static var api: Api? { read().map { Api(server: $0.server, token: $0.token) } }
}
