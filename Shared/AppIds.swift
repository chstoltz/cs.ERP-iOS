import Foundation

/**
 Kennungen der beiden Apps aus diesem Repository. Das Kennzeichen KUNDEN setzt project.yml bei allen Bestandteilen der App für Kund:innen.
 - cs.ERP MA (Mitarbeiter:innen): it.erpel.fruit – die bisherige App, daran hängen CarPlay-Freigabe, Push und TestFlight
 - cs.ERP (Kund:innen): it.erpel.portal
 */
enum AppIds {
    #if KUNDEN
    static let name = "cs.ERP"
    static let bundle = "it.erpel.portal"
    static let scheme = "erpelportal"
    #else
    static let name = "cs.ERP MA"
    static let bundle = "it.erpel.fruit"
    static let scheme = "erpelfruit"
    #endif

    static let team = "ZL473TCU8U"
    /// Schlüsselbund-Gruppe von App und Widget, ebenso von Uhr-App und Komplikation; nichts Geheimes ablegen
    static let widgetGroup = team + "." + bundle + ".shared"
    static let widgetService = bundle + ".widget"
}
