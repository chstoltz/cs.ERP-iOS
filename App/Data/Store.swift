import Foundation
import Security
import CsKit

/**
 Einstellungen und Zugang. Das Token liegt im Schlüsselbund (nur dieses Gerät, nach dem ersten Entsperren – der Abgleich im
 Hintergrund braucht es); Passwörter werden nie gespeichert.
 */
final class Store {
    private let defaults = UserDefaults.standard
    private static let service = AppIds.bundle

    var server: String {
        get { defaults.string(forKey: "server") ?? "" }
        set { defaults.set(newValue, forKey: "server") }
    }

    var token: String? { Keychain.read(service: Self.service, account: "token") }

    var boot: JSON? {
        get { defaults.data(forKey: "boot").flatMap { try? JSON(parsing: $0) } }
        set { defaults.set(newValue?.data(), forKey: "boot") }
    }

    /// „staff“ oder „customer“
    var kind: String { defaults.string(forKey: "kind") ?? "" }

    /// auto, light, dark
    var theme: String {
        get { defaults.string(forKey: "theme") ?? "auto" }
        set { defaults.set(newValue, forKey: "theme") }
    }

    var geofence: Bool {
        get { defaults.bool(forKey: "geofence") }
        set { defaults.set(newValue, forKey: "geofence") }
    }

    /// APNs-Gerätekennung, die cs.ERP kennt; leer = noch nicht angemeldet
    var pushToken: String {
        get { defaults.string(forKey: "push_token") ?? "" }
        set { defaults.set(newValue, forKey: "push_token") }
    }

    /// Nach Ablauf des Zugangs: Grund für die Anmeldeseite.
    var signedOutReason: String {
        get { defaults.string(forKey: "signed_out") ?? "" }
        set { defaults.set(newValue, forKey: "signed_out") }
    }

    func signIn(server: String, token: String, kind: String) {
        self.server = server
        Keychain.write(token, service: Self.service, account: "token")
        defaults.set(kind, forKey: "kind")
        defaults.removeObject(forKey: "signed_out")
    }

    /// Nur der Zugang; Warteschlange und Einstellungen bleiben für die erneute Anmeldung.
    func dropToken() {
        Keychain.delete(service: Self.service, account: "token")
        defaults.removeObject(forKey: "push_token")
    }

    /// Alles vergessen außer Server und Darstellung.
    func clear() {
        let (s, t) = (server, theme)
        reset()
        server = s
        theme = t
    }

    /// Wirklich alles (App zurücksetzen).
    func reset() {
        Keychain.delete(service: Self.service, account: "token")
        if let id = Bundle.main.bundleIdentifier { defaults.removePersistentDomain(forName: id) }
        for key in defaults.dictionaryRepresentation().keys { defaults.removeObject(forKey: key) }
    }
}

