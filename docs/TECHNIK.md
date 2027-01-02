# cs.ERP-iOS – Technik

Zwei Apps für iPhone, iPad und Apple Watch aus einem Quellcode – Gegenstück zu cs.ERP (Android):

- **cs.ERP** für Kund:innen (`it.erpel.portal`, App Store): Übersicht, Termine, Anfragen, Live-Anfahrt, Meine IT, Belege.
  Fragt nie nach dem Standort.
- **cs.ERP MA** für Mitarbeiter:innen (`it.erpel.fruit`, TestFlight): der volle Umfang der früheren gemeinsamen App.

Jede App nimmt nur die eigene Kontoart an; bei der anderen nennt sie die richtige App. cs.ERP-iOS heißt nur noch das öffentliche Repository bei
GitHub, in dem die Apps gebaut werden; entwickelt wird im Ordner `ios/` von cs.App, `tools/oeffentlich.sh` überträgt den Stand.

## Aufbau

| Ordner | Inhalt |
|---|---|
| `CsKit/` | Swift-Paket mit der Logik ohne Oberfläche (JSON, API, Warteschlange, Termine, Geofencing, Erinnerungen). Läuft auch unter Linux: `swift test --package-path CsKit` |
| `App/`, `Watch/`, `Widget/`, `WatchWidget/`, `Shared/` | gemeinsamer Teil beider Apps (iOS 17+, watchOS 10+): Zugang, Warteschlange, Bausteine der Oberfläche, Uhr mit eigenem Zugang (Einmal-Code über das iPhone oder Anmeldung auf der Uhr), Widget, Komplikation. `Shared/AppIds.swift` enthält die Kennungen |
| `Team/` | nur cs.ERP MA: Einsatz, Tickets, Kund:innen, IT, Belege, Standort, CarPlay, Live-Aktivität, Kurzbefehle, Teilen- und Dateien-Erweiterung, Uhr mit Ein-/Auschecken |
| `Kunden/` | nur cs.ERP: Kundenansicht für iPhone, iPad und Uhr |
| `project.yml` | Beschreibung des Xcode-Projekts für [XcodeGen](https://github.com/yonaskolb/XcodeGen); `tools/projekt.sh` erzeugt daraus `CsErp.xcodeproj` mit den Schemata `CsErpMA` und `CsErpPortal`, dazu Info.plist und Berechtigungen. Alles liegt im Git, wird aber nie von Hand geändert |
| `tools/apple.py` | App-Kennungen, Berechtigungen, Name und Testgruppe bei Apple anlegen; `--zeigen` zeigt nur, was fehlt |
| `tools/mac.sh`, `tools/release.sh`, `tools/upload.py` | auf einem Mac per SSH bauen, hier signieren, zu TestFlight hochladen (siehe Apple-Konto.md) |
| `ci_scripts/` | Prüfungen für Xcode Cloud: Projekt passt zu `RELEASE`, Archiv vollständig, cs.ERP ohne Standort |

Was die Apps unterscheidet, steht in `Team/App/Product.swift` und `Kunden/App/Product.swift` (gleiche Namen, je App eine Fassung). Nur wo das
nicht reicht, steht `#if KUNDEN`. Gleich benannte Dateien darf es innerhalb eines Bestandteils nicht geben.

Entwickelt wird ohne Mac: Die Logik wird unter Linux getestet (`swift test --package-path CsKit`), `tools/check.py` prüft Syntax und
Verweise aller Bestandteile. Gebaut, signiert und an TestFlight geliefert wird mit Xcode Cloud; Einrichtung und Alltag stehen in
[docs/Apple-Konto.md](Apple-Konto.md), Abschnitt 6. Reserve ist GitHub Actions (`.github/workflows/release.yml`, Gerätebuild ohne
Signatur, nur von Hand mit `gh workflow run release.yml`, ab 2027); dann wird lokal signiert und hochgeladen (`tools/release.sh`,
`tools/upload.py`).

Die Version steht in `RELEASE` im Hauptordner (gemeinsam mit Android, `ios/RELEASE` verweist darauf), wie bei cs.ERP als
Hauptrelease.Featurerelease.Bugfixrelease, ein Hotfix als `-HF<n>`.
`tools/projekt.sh` überträgt sie ins Projekt.

## Funktionen

„Mitarbeiter:innen“ meint cs.ERP MA, „Kund:innen“ cs.ERP.

- Anmelden mit QR-Code (VisionKit) oder E-Mail/Passwort mit zweitem Faktor; Token im Schlüsselbund
- Mitarbeiter:innen: Einsatz mit Ein- und Auschecken samt Standort, Termine (anlegen, bestätigen, verschieben, absagen),
  Tickets mit Verlauf, Antworten und Anhängen, Kund:innen mit Ansprechpersonen, IT-Dokumentation, Artikel, Belege mit Positionen,
  Datenblätter zum Ansehen und Bearbeiten
- Kund:innen: Übersicht, Termine (absagen, anfragen), Anfragen mit Anhängen, Live-Anfahrt mit OSM-Karte über cs.ERP, Meine IT, Belege (PDF)
- Hintergrund (Standort nur cs.ERP MA): automatisches Einchecken am Terminort (überwachte Bereiche, dann genaue Ortung), Hinweis beim Verlassen,
  Live-Anfahrt für Kund:innen bis zum Einchecken, Erinnerungen als geplante Mitteilungen, Abgleich per Hintergrundaufgabe
- cs.ERP MA ab 2026.12.4: Einkauf unter „Mehr“ (Bedarf, Suche, Preise, Angebote, Bestellungen; cs.ERP ab 2026.12.41). `Team/App/ServerPage.swift`
  zeigt dafür Seiten, die der Server beschreibt; Aktionen darauf gehen sofort raus und nie in die Warteschlange
- cs.ERP MA ab 2026.12.5: Telefonieren mit der eigenen Nebenstelle (`Team/App/Phone.swift`, liblinphone ohne Video als Swift-Paket). Den SIP-Zugang
  vergibt cs.ERP, Anmeldung und Ton gehen als WebSocket über HTTPS zur Telefonvermittlung in cs.ERP (`Team/App/Tunnel.swift`, ab cs.ERP 2026.12.54). Im Hintergrund ist die App abgemeldet und wird über PushKit geweckt
  (Thema `it.erpel.fruit.voip`, gleicher Schlüssel wie die übrigen Mitteilungen); Anrufe zeigt CallKit. Im Simulator nicht prüfbar
- cs.ERP MA ab 2026.12.7 (cs.ERP ab 2026.12.55): Telefon-App unter „Mehr“ (`Team/App/PhoneBook.swift`: Wählfeld mit Suche, Favoriten, Anrufe, „Nicht stören“), zwei
  Gespräche mit Wechseln, Konferenz (`CXSetGroupCallAction`) und Verbinden mit und ohne Rückfrage; beim Annehmen öffnet sich der Kundeneintrag, wenn die App im Vordergrund ist.
  CarPlay-Reiter „Telefon“ (Verpasst, Favoriten, Nächste Einsätze, Zuletzt), Siri über `CallFavoriteIntent` und `INStartCallIntent` (Anrufliste und Kontakte von iOS)
- cs.ERP MA ab 2026.12.7: Tools unter „Mehr“ (`Team/App/Tools.swift` und `ServerPage.swift`). Was „von diesem Gerät“ gemessen wird, steht in `CsKit`: `Probe.swift` mit dem
  C-Teil `CNet` (Ping über ICMP-Datagramme, Traceroute, DNS, Ports, Netzwerkscan) und `Tls.swift` (Network.framework, STARTTLS als `NWProtocolFramer`). Kennwörter entstehen
  im Gerät (`Passwords.swift`). Tests: `ProbeTests`, TLS am Mac mit `tools/tls-test.sh`; beide messen nur gegen 127.0.0.1
- Warteschlange: Änderungen ohne Netz werden vorgemerkt und mit Idempotency-Key gesendet
- Fotos als Anhang werden verkleinert und ohne Metadaten (Aufnahmeort) neu gespeichert
- Einstellungen: App-Sperre, Darstellung, Abmelden, App zurücksetzen; cs.ERP MA: Mobilnummer, automatisches Einchecken, Puffer für „Zeit loszufahren“
- cs.ERP MA ab 2026.12.2: Wischgesten und Kontextmenüs mit Vorschau, Teilen und Kalender, Ladesäulen am Einsatz, Unterschrift je Termin
  abwählbar, Push „Zeit loszufahren“, Live-Aktivität, Kurzbefehle und Siri (App Intents), interaktives Widget, Spotlight,
  Fokus-Filter, Tipps (TipKit), Dokumentenscanner und Texterkennung für Seriennummern, Teilen-Erweiterung und Ablage in der App
  „Dateien“ (File Provider)
- iPad (cs.ERP): Übersicht, Termine und Meine IT einspaltig in Lesebreite, Anfragen und Mehr zweispaltig (`AppTab.split`)
- iPad (cs.ERP MA): markierte Auswahl, dreispaltige Kundenansicht, Wochenraster, Tastaturkürzel, mehrere Fenster, Drag & Drop, Apple Pencil
- Apple Watch: Komplikation und Smart Stack in beiden Apps; cs.ERP MA: laufende Einsatzdauer, Verspätung 10/15/30 Min., Doppeltipp, Fahrzeugstatus

Apple Push über cs.ERP (ab Migration 087); Einrichtung des Apple-Kontos: [docs/Apple-Konto.md](Apple-Konto.md).

Einmalige Schritte für die Trennung in zwei Apps: [docs/Apple-Konto.md](Apple-Konto.md), Abschnitt 5.

## Datenschutz

Keine Analyse- oder Werbedienste; einzige fremde Bibliothek ist liblinphone (nur cs.ERP MA, zum Telefonieren). Kartenkacheln kommen über den eigenen cs.ERP-Server
(OpenStreetMap). Im Repository liegen nur App-Code und erfundene Testdaten.

## Lizenz

cs.ERP-iOS steht unter der GNU Affero General Public License, Version 3 oder später (AGPL-3.0-or-later), mit einer zusätzlichen
Erlaubnis für App-Stores. Siehe [LICENSE](../LICENSE) und [NOTICE.md](../NOTICE.md). Copyright © 2026 Christoph Stoltz.
