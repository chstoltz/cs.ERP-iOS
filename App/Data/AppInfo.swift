import Foundation

/// Version aus RELEASE (JJJJ.MM.X.Y, ggf. mit -beta); Apples Versionsnummer kennt nur drei Zahlen.
enum AppInfo {
    static let version = value("CsErpVersion") ?? value("CFBundleShortVersionString") ?? "0"

    static let license = "Freie Software unter der GNU Affero General Public License, Version 3 oder später (AGPL-3.0-or-later), ohne Gewährleistung. "
        + "© 2026 Christoph Stoltz. Den Quellcode gibt es kostenlos auf Anfrage an kontakt@stoltz-it.de."

    private static func value(_ key: String) -> String? { Bundle.main.object(forInfoDictionaryKey: key) as? String }
}
