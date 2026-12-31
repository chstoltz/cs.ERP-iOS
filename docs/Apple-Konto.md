# Apple-Konto: was cs.ERP und cs.ERP MA brauchen

Seit Version 2026.12.3 entstehen aus diesem Repository zwei Apps:

| App | Für | Kennung | Verteilung |
|---|---|---|---|
| **cs.ERP** | Kund:innen | `it.erpel.portal` (neu) | App Store, mit Prüfung durch Apple |
| **cs.ERP MA** | Mitarbeiter:innen | `it.erpel.fruit` (die bisherige App, umbenannt) | nur TestFlight, interne Tests |

cs.ERP MA behält die bisherige Kennung, weil daran die CarPlay-Freigabe, die Profile und die TestFlight-Installationen hängen.
**Zu tun ist der Abschnitt [6.2](#62-am-mac-je-app-einmal).** Die Abschnitte 1 bis 4 erklären die Grundlagen.

Checkliste für die Einrichtung im Apple-Developer-Konto und in App Store Connect. Geheimes (Schlüssel, Zertifikate)
gehört **nie** in einen Chat, eine E-Mail oder dieses Repository. Es wird entweder direkt in cs.ERP eingetragen oder
liegt nur auf dem Entwicklungsrechner.

Webseiten:
- Developer-Konto: <https://developer.apple.com/account> → „Certificates, Identifiers & Profiles“
- App Store Connect: <https://appstoreconnect.apple.com>

---

**Stand 15.12.2026 (heutige cs.ERP MA):** 1, 2.1–2.4, 3.1 und 3.2 erledigt. Build 0.1.0 (2) ist über `tools/release.sh` + `tools/upload.py` hochgeladen und von Apple angenommen. TestFlight intern eingerichtet; erster Gerätetest erfolgreich (Verbinden, Termine, Erinnerungs-Push, automatisches Einchecken). Hinweis von Apple: ab April 2027 nur noch Builds mit dem iOS-27-SDK (Xcode 27) – Runner dann umstellen.

## 1. Angaben, die ich brauche (nicht geheim, dürfen in den Chat)

| # | Angabe | Wo zu finden | Wofür |
|---|---|---|---|
| 1.1 | **Team-ID** (10 Zeichen, z. B. `A1B2C3D4E5`) | Developer-Konto → Membership details | trage ich in die Projektdatei ein; Signatur, cs.ERP |
| 1.2 | **Kontoart**: Einzelperson oder Organisation | Membership details | Als Anbieter steht im App Store bei einer Einzelperson Ihr Name, bei einer Organisation der Firmenname (dafür ist eine D-U-N-S-Nummer nötig) |
| 1.3 | **Bundle-ID bestätigen**: `it.erpel.portal` für cs.ERP (Watch: `it.erpel.portal.watchkitapp`) | – | Lässt sich nach der ersten Einreichung nicht mehr ändern |
| 1.4 | **Name im App Store** (öffentlich, höchstens 30 Zeichen, muss frei sein) | wird beim Anlegen der App geprüft | „cs.ERP“ für die App der Kund:innen; „cs.ERP-iOS“ heißt nur das Repository |
| 1.5 | **Adresse der Datenschutzerklärung** (öffentlich erreichbar, muss die App abdecken: Konto- und Kontaktdaten, Anfragen mit Anhängen, Push; kein Standort) | eigene Website | Pflichtangabe im App Store |
| 1.6 | **Support-Adresse** (Webseite mit Kontakt) | eigene Website | Pflichtangabe im App Store |

## 2. Im Developer-Konto einrichten

### 2.1 App-IDs (Identifiers → „+“ → App IDs → App)
- `it.erpel.fruit`, Beschreibung z. B. „cs.ERP Fruit“.
  - Capabilities anhaken: **Push Notifications** und **Time Sensitive Notifications**.
- `it.erpel.fruit.watchkitapp`, Beschreibung z. B. „cs.ERP Fruit Watch“, ohne Capabilities.

### 2.2 Push-Schlüssel für cs.ERP (Keys → „+“)
- Name z. B. „cs.ERP Push“, **Apple Push Notifications service (APNs)** anhaken.
  - Falls gefragt wird: Umgebung „Sandbox & Production“.
- Die Datei `AuthKey_XXXXXXXXXX.p8` lässt sich **nur einmal** herunterladen. Bitte sicher aufbewahren.
- **Nicht an mich schicken.** Sie tragen die Angaben selbst in cs.ERP ein, unter Admin → Einstellungen → System, Abschnitt „iOS-App“:
  - Team-ID (1.1)
  - Key-ID (die 10 Zeichen im Dateinamen bzw. in der Schlüsselliste)
  - Inhalt der .p8-Datei: im Texteditor öffnen und alles einfügen
  - Bundle-ID `it.erpel.fruit`
- Danach in cs.ERP „Anmeldung bei Apple prüfen“ drücken. Erwartet wird „Anmeldung bei Apple erfolgreich.“
- Voraussetzung: das Update von cs.ERP mit Migration 087 ist eingespielt (`bin/deploy`).

### 2.3 Zertifikat zum Signieren (später, wenn die erste Testversion ansteht)
- Der private Schlüssel liegt nur auf dem Entwicklungsrechner im Ordner `~/.cs-erp-ios-signing/` (nur für das eigene Benutzerkonto lesbar).
- Certificates → „+“ → **Apple Distribution** → die Datei `~/.cs-erp-ios-signing/Distribution.certSigningRequest`
  hochladen → Zertifikat herunterladen (`distribution.cer`) und in denselben Ordner legen.

### 2.4 Provisioning Profiles (später, nach 2.3)
- Profiles → „+“ → **App Store Connect** → App-ID `it.erpel.fruit` → Zertifikat aus 2.3 → herunterladen.
- Dasselbe für `it.erpel.fruit.watchkitapp`.
- Beide `.mobileprovision`-Dateien kommen nach `~/.cs-erp-ios-signing/`.

## 3. In App Store Connect einrichten

### 3.1 App anlegen (Apps → „+“ → Neue App)
- Plattform iOS
- Name wie in 1.4
- Primäre Sprache Deutsch
- Bundle-ID `it.erpel.fruit`
- SKU frei wählbar (nur im eigenen Konto sichtbar)
- Zugriff „Uneingeschränkt“

### 3.2 Schlüssel zum Hochladen (Benutzer und Zugriff → Integrationen → App Store Connect API → „+“)
- Name z. B. „cs.ERP-iOS Upload“, Rolle **App-Manager**.
- Die `.p8`-Datei lässt sich nur einmal herunterladen. Sie gehört **nicht** in den Chat, sondern in den Ordner aus 2.3.
- In den Chat dürfen: **Key-ID** und **Issuer-ID** (steht über der Schlüsselliste).
- Die .p8-Datei ebenfalls nach `~/.cs-erp-ios-signing/`. Damit lade ich die signierte App von diesem PC hoch. Der Mac in GitHub sieht weder Zertifikat noch Schlüssel.

### 3.3 Angaben für die Prüfung von cs.ERP (vor der ersten Einreichung, TestFlight intern geht ohne)

Gegenüber der alten App entfallen: Standort „Immer“ samt Video, CarPlay-Video, der Zugang für Mitarbeiter:innen und die
Teilen- und Dateien-Erweiterung.

- **Demo-Zugang:**
  - Apple prüft die App mit einem echten Zugang: ein aus dem Internet erreichbarer cs.ERP-Server mit **erfundenen Daten**.
  - cs.ERP bringt das mit (`bin/console demo:refresh`, Anleitung in docs/TECHNIK.md von cs.ERP unter „Demo-Server“); ein Termin der
    Demo-Kundin liegt immer im Live-Fenster.
  - Zugang: `kunde@example.com`, Passwort aus `demo.password` der Konfiguration.
  - In App Store Connect unter „App-Review-Informationen“: „Anmeldung erforderlich“ ankreuzen und diesen Zugang eintragen.
- **Hinweis für die Prüfer:innen** (Notizen, englisch; Adresse und Passwort einsetzen):

  > cs.ERP is the customer app of IT service companies that run their own cs.ERP server (self-hosted). Customers see
  > their appointments, support requests, invoices and IT documentation. There is no sign-up in the app; accounts are
  > created by the service company.
  >
  > Demo server: enter `<demo address>` as server on the sign-in screen, then kunde@example.com / `<password>`.
  > The appointment "Drucker einrichten (Live-Anfahrt)" always shows the technician approaching on the map (simulated).
  >
  > The app never asks for the user's location. The map shows the technician's position provided by the server.
  > Camera: scanning the pairing QR code and attaching photos to a support request.
  > Invoices are for services provided outside the app; nothing can be purchased in the app.

- **Entwurf eintragen:** `tools/appstore.py` trägt Texte (`docs/appstore/`), Kategorie, Altersfreigabe, Preis (kostenlos), Länder
  (Deutschland, Österreich, Schweiz, Liechtenstein, Luxemburg), Version und neuesten Build ein, mit `--bilder` die Bildschirmfotos und mit
  `--pruefung` Kontakt und Demo-Zugang aus einer Datei außerhalb des Repositorys. Es reicht nichts ein; die Veröffentlichung nach
  bestandener Prüfung ist auf „von Hand“ gestellt.
- **Nur auf der Webseite möglich:** App-Datenschutz (nächster Punkt) und der Händlerstatus nach dem Gesetz über digitale Dienste
  (Geschäft → Vereinbarungen → Compliance → „Digital Services Act“); ohne diese Angabe nimmt Apple keine neue App an. Als Händler:in zeigt Apple Anschrift,
  Telefonnummer und E-Mail-Adresse öffentlich auf der App-Seite.
- **App-Datenschutz** (muss zu `Kunden/App/PrivacyInfo.xcprivacy` passen); alles „mit der Identität verknüpft“, nur für
  App-Funktionen, kein Tracking, keine Werbung, keine Analyse:
  - Kontaktdaten: Name, E-Mail-Adresse
  - Nutzerinhalte: Kundensupport, Fotos oder Videos, andere Nutzerinhalte
  - Kennungen: Geräte-ID (Kennzeichen für Push)
  - Standort: **nein**
- **Altersfreigabe:** eingetragen: Nachrichten (Anfragen) und geteilter Standort (Technik auf der Karte) ja, alles andere nein; ergibt „4+“.
- **Verschlüsselung:** Nur HTTPS, das ist in der App bereits als „keine meldepflichtige Verschlüsselung“ hinterlegt.
- **Bildschirmfotos** (mit dem Demo-Server):
  - iPhone 6,9″ (1320 × 2868), iPad 13″ (2064 × 2752) und Apple Watch
  - Am einfachsten auf Ihren Geräten (Seitentaste + Lautstärke hoch). 6,5″ (1284 × 2778) wird ebenfalls angenommen.

### 3.4 CarPlay und Telefonieren

cs.ERP MA zeigt den Reiter „Telefon“ mit der vorhandenen CarPlay-Freigabe (Fahraufgaben). Für die interne Verteilung über TestFlight ist nichts zu tun; Klingeln, Annehmen und
Auflegen im Auto macht iOS selbst.

Apple ordnet Apps zum Telefonieren einer eigenen CarPlay-Kategorie zu („Communication“). Diese Freigabe wäre nötig, wenn cs.ERP MA einmal in den App Store oder in einen externen
Test soll oder Apple die Zuordnung beanstandet. Dann unter <https://developer.apple.com/contact/carplay/> für `it.erpel.fruit` die Kategorie „Communication“ beantragen. Nach der
Zusage kommt `com.apple.developer.carplay-communication` in `project.yml` dazu und das Profil wird neu erstellt.

## 4. Testen auf Ihren Geräten

- Am einfachsten über **TestFlight**. Dafür braucht es keine Geräte-IDs und keine eigenen Profile.
- Sie installieren die App „TestFlight“ aus dem App Store und werden in App Store Connect als interner Tester eingetragen.
  - Das geht unter Benutzer und Zugriff bzw. TestFlight → Interne Tests.
- Für Push aus cs.ERP muss 2.2 erledigt sein.
- TestFlight-Versionen nutzen bereits die Produktionsumgebung von Apple Push.
- cs.ERP MA bleibt dauerhaft bei internen Tests: ohne Prüfung durch Apple, bis zu 100 Personen, die in App Store Connect als
  Benutzer:innen eingetragen sind. **Jeder Build läuft nach 90 Tagen ab** – spätestens dann muss ein neuer hochgeladen sein.

## 5. Trennung in zwei Apps (einmalig)

Am 23.12.2026 über `tools/apple.py` erledigt: alle zehn App-Kennungen samt Berechtigungen, Umbenennung der bisherigen App in „cs.ERP MA“.
Auch 5.1, 5.2 und die Testgruppen sind seit dem 23.12.2026 erledigt; **weiter geht es am Mac mit Abschnitt [6.2](#62-am-mac-je-app-einmal).**
Neueste Builds: cs.ERP 2026.12.4 (19) vom 23.12.2026, läuft am 23.03.2027 ab; cs.ERP MA 2026.12.6 (21) vom 25.12.2026, läuft am 25.03.2027 ab. Beide über Macswarm gebaut und zu TestFlight hochgeladen.
Zum Nachlesen die zwei Schritte, die Apple für Programme nicht freigibt:

### 5.1 Eine App-Gruppe (für den Ort „cs.ERP MA“ in der Dateien-App)

<https://developer.apple.com/account/resources/identifiers/list>

1. „+“ → **App Groups** → Continue. Beschreibung `cs.ERP MA`, Kennung `group.it.erpel.fruit` → Continue → Register.
2. In der Liste `it.erpel.fruit` öffnen → Zeile **App Groups** (schon angehakt) → **Configure** → `cs.ERP MA` anhaken → Continue → Save.
3. Dasselbe bei `it.erpel.fruit.fileprovider`.

### 5.2 Die App cs.ERP anlegen

<https://appstoreconnect.apple.com/apps> → „+“ → Neue App:

| Feld | Wert |
|---|---|
| Plattform | iOS |
| Name | `cs.ERP` (noch vergeben? später erneut oder `cs.ERP Kundenportal`; auf dem Gerät heißt sie trotzdem cs.ERP) |
| Primäre Sprache | Deutsch |
| Bundle-ID | `it.erpel.portal` |
| SKU | frei wählbar (nur im eigenen Konto sichtbar) |
| Benutzerzugriff | Uneingeschränkt |

Danach `tools/apple.py` noch einmal aufrufen: legt die interne Testgruppe an. `tools/apple.py --zeigen` zeigt, was fehlt.

### 5.3 Profile

Mit Xcode Cloud nicht nötig. Nur für den Reserveweg über GitHub: nach 5.1 `tools/apple.py --profile`.

### 5.4 Push

Der Push-Schlüssel (2.2) gilt für das ganze Konto und bleibt. In cs.ERP ist nichts umzustellen, nötig ist Version 2026.12.35 oder neuer.

### 5.5 Bauen, signieren, hochladen (ab 1. Januar 2027)

Reserveweg über GitHub; üblich ist Abschnitt [6](#6-xcode-cloud).

```
gh workflow run release.yml            # beide Apps; nur eine: -f app=it bzw. -f app=ma
tools/release.sh ma && tools/upload.py
tools/release.sh it && tools/upload.py
```

### 5.6 Auf den Geräten

- Wer die bisherige App nutzt, bekommt sie als cs.ERP MA aktualisiert und bleibt mit einem Konto für Mitarbeiter:innen angemeldet.
- Ein Kundenkonto in der bisherigen App wird abgemeldet, mit Hinweis auf cs.ERP.

## 6. Xcode Cloud

Baut, signiert und liefert an TestFlight, ohne eigenes Zertifikat und ohne Profile. In der Mitgliedschaft sind 25 Stunden im Monat
enthalten, der Rest verfällt. Den ersten Workflow je App legt nur Xcode an, dafür braucht es **einmal einen Mac** (geliehen oder
tageweise gemietet). Danach geht alles in App Store Connect im Browser.

### 6.1 Vorher

- Abschnitte 5.1 und 5.2 erledigt.
- Angemeldet wird mit dem Apple-Konto, dem die Mitgliedschaft gehört (Account Holder oder Admin), samt Gerät für den zweiten Faktor.
- Zugang zu GitHub mit Verwaltungsrecht für das Repository.
- Auf dem Mac: aktuelles Xcode aus dem App Store. Ab April 2027 verlangt Apple Xcode 27.

### 6.2 Am Mac, je App einmal

1. Xcode → Settings → Accounts → „+“ → Apple Account anmelden.
2. „Clone Git Repository“ → das Repository cs.ERP-iOS → `CsErp.xcodeproj` öffnen. Nichts am Projekt ändern, auch wenn Xcode „Update to
   recommended settings“ anbietet.
3. Links den **Report Navigator** (letztes Symbol) → Reiter **Cloud** → **Get Started**.
4. Produkt **CsErpMA** wählen → Next → **Edit Workflow** und einstellen wie unter 6.3 → Save.
5. **Grant Access**: GitHub öffnet sich; dort „Only select repositories“ und nur cs.ERP-iOS freigeben.
6. Branch `main` → **Start Build**.
7. Schritte 3 bis 6 für **CsErpPortal** wiederholen.
8. Erst wenn beide Workflows in App Store Connect stehen (App → Xcode Cloud): in Xcode und im Browser abmelden, einen gemieteten Mac löschen.

Scheitert der erste Build, muss der Mac nicht stehen bleiben: Protokolle gibt es auch in App Store Connect.

### 6.3 Einstellungen der Workflows

| | cs.ERP MA | cs.ERP |
|---|---|---|
| Start | „Branch Changes“ **entfernen** (sonst baut jeder Push); dafür „Manual Start“ und „On a Schedule for a Branch“, `main`, wöchentlich | „Branch Changes“ **entfernen**; nur „Manual Start“, `main` |
| Umgebung | neueste Xcode-Version (keine Beta) | ebenso |
| Aktion | Archive – iOS, Schema `CsErpMA`, „TestFlight (Internal Testing Only)“ | Archive – iOS, Schema `CsErpPortal`, „TestFlight and App Store“ |
| Danach | „TestFlight Internal Testing“ mit der eigenen Testgruppe | ebenso |

Der Zeitplan hält cs.ERP MA am Leben: TestFlight-Versionen laufen nach 90 Tagen ab.
cs.ERP wird nach dem Test in App Store Connect von Hand zur Prüfung eingereicht (Angaben in 3.3).

### 6.4 Im Alltag

- Bauen: App Store Connect → App → Xcode Cloud → Workflow → **Start Build**.
- Nach Änderungen an `project.yml`, `RELEASE` oder an der Liste der Dateien: `tools/projekt.sh`, Ergebnis mit committen. Passt die Version
  nicht, bricht `ci_scripts/ci_post_clone.sh` den Build mit Hinweis ab.
- `ci_scripts/ci_post_xcodebuild.sh` prüft das Archiv: alle Bestandteile da, cs.ERP ohne Standort.
- Buildnummern vergibt Xcode Cloud ab 1. Wer dieselbe Version auch über GitHub hochlädt, kann eine Nummer doppelt vergeben.

## Kurzfassung: wohin was gehört

| Was | Wohin |
|---|---|
| Team-ID, Kontoart, Namen, Datenschutz- und Support-Adresse, Key-ID und Issuer-ID des Upload-Schlüssels | Chat |
| APNs-Schlüssel (.p8) mit Key-ID | direkt in cs.ERP (Einstellungen → System) |
| Upload-Schlüssel (.p8), Zertifikat (.cer), Profile (.mobileprovision); nur für den Reserveweg über GitHub | `~/.cs-erp-ios-signing/` auf dem Entwicklungsrechner |
| Demo-Server und Testkonten | App Store Connect (Angaben für die Prüfung) |

## Übersetzen und testen ohne eigenen Mac (Macswarm)

Seit dem 23.12.2026 gibt es einen gemieteten Mac (`ssh macswarm`, Xcode 27.3): zum Übersetzen und für die Simulatoren. Er hat nur ein Terminal,
**keinen Bildschirm** – Xcode Cloud (Abschnitt 6.2) lässt sich dort nicht einrichten. Schlüssel, Zertifikate und Apple-Anmeldung kommen nie dorthin,
nur der Quelltext:

```
git archive HEAD | ssh macswarm 'mkdir -p ~/workspace/fruit && tar -x -C ~/workspace/fruit'
ssh macswarm 'cd ~/workspace/fruit && xcodebuild -project CsErp.xcodeproj -scheme CsErpMA -destination "generic/platform=iOS" CODE_SIGNING_ALLOWED=NO build | tail -20'
```

Der Mac schaltet sich zehn Minuten nach der letzten Nutzung ab; abgerechnet wird nach Laufzeit.

### Bauen und zu TestFlight hochladen

Buildnummer: höher als jede bisherige der App. Signiert wird auf diesem PC mit den Profilen aus `tools/apple.py --profile`.

```
tools/mac.sh 19
tools/release.sh ma build/unsigned/CsErpMA-unsigned.zip && tools/upload.py
tools/release.sh it build/unsigned/CsErpPortal-unsigned.zip && tools/upload.py
```
