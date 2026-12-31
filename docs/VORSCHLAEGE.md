# Verbesserungsvorschläge für cs.ERP MA

Entstanden vor der Trennung in zwei Apps; alles hier betrifft die App für Mitarbeiter:innen.

**Stand 20.12.2026:** alle Punkte sind mit Version 2026.12.2-beta umgesetzt (Code fertig, auf einem Gerät noch nicht gebaut; erster Build im Januar). Ausnahmen: iOS 3 „Erledigt“ per Wischen nach rechts wie besprochen; watchOS 7 (Diktat) nutzt die normale Diktierfunktion der Tastatur. Zusätzlich: Ladesäulen am Einsatz, Unterschrift abwählbar, Push „Zeit loszufahren“, Fahrzeugstatus auf der Uhr, Ablage in der App „Dateien“ und Teilen aus anderen Apps.

Ursprüngliche Ideensammlung. Jeder Punkt nennt kurz den Nutzen und den ungefähren Aufwand (S = klein, M = mittel, L = groß).
Was die App schon kann, steht nicht hier: App-Sperre, Widget „Nächster Einsatz“, CarPlay, Watch-App mit Einchecken/Auschecken, Unterschrift beim Auschecken, Offline-Warteschlange.

## iOS (iPhone)

1. **Live-Aktivität für den laufenden Einsatz (ActivityKit)** – nach dem Einchecken auf dem Sperrbildschirm und in der Dynamic Island: Kund:in, Dauer seit dem Einchecken, Knopf „Auschecken“. Vor dem Termin zeigt sie die Zeit bis zum Beginn und „Ich verspäte mich“. *M*
2. **App Intents und Kurzbefehle** – „Nächster Einsatz“, „Einchecken“, „Ich verspäte mich (15 Min.)“, „Ticket anlegen“ für Siri, die Kurzbefehle-App, den Action-Button und das Kontrollzentrum (iOS 18). Damit wird auch das Widget interaktiv (Einchecken direkt aus dem Widget). *M*
3. **Wischgesten in Listen** – Termine: nach links „Absagen“, nach rechts „Erledigt“; Tickets: „Schließen“ bzw. „Mir zuweisen“. *S*
4. **Kontextmenüs mit Vorschau** – langes Drücken auf Kundeneintrag, Termin oder Ticket zeigt eine Vorschau und Aktionen wie Anrufen, Route, Ticket anlegen. *S*
5. **Spotlight-Suche** – Kund:innen und offene Tickets per Core Spotlight indizieren (nur Name und Nummer, keine sensiblen Daten); Tippen öffnet direkt den Eintrag. *M*
6. **Haptisches Feedback** – kurzes Feedback bei Einchecken, Auschecken, Erledigt und bei Fehlern (`sensoryFeedback`). *S*
7. **Fotos am Einsatz mit Dokumentenscanner** – VisionKit-Scanner für Lieferscheine und Typenschilder; Seriennummern per Texterkennung direkt in das Asset übernehmen. *M*
8. **Teilen** – Termin oder Ticket über `ShareLink` als Text mit Link an Kolleg:innen weitergeben; Termin in den Kalender übernehmen. *S*
9. **Tipps beim ersten Start (TipKit)** – kurze Hinweise auf Wischgesten, CarPlay und die Watch-App, jeweils nur einmal. *S*
10. **Fokus-Filter** – im Fokus „Arbeit“ nur dienstliche Benachrichtigungen, nach Feierabend gar keine (außer Einsatz heute). *S*

## iPadOS

1. **Auswahl in der Seitenleiste hervorheben** – der rechts geöffnete Eintrag bleibt links markiert (Listen mit `selection`), sodass man beim Durchblättern sieht, wo man ist. *S*
2. **Tastaturkürzel** – ⌘N neuer Termin/Ticket je nach Reiter, ⌘F Suche, ⌘R aktualisieren, ⌘1–5 Reiter wechseln, Pfeiltasten in Listen (`keyboardShortcut`). Mit Magic Keyboard wird die App so ohne Finger bedienbar. *S*
3. **Mehrere Fenster** – Kund:in oder Ticket in einem eigenen Fenster öffnen (`openWindow`), z. B. links das Ticket, rechts die Kundendaten in Stage Manager. *M*
4. **Drag & Drop** – Dateien und Fotos aus „Dateien“ oder „Fotos“ direkt auf einen Termin oder ein Ticket ziehen (`dropDestination`). *M*
5. **Apple Pencil** – Unterschrift beim Auschecken mit Druckstärke (PencilKit) und handschriftliche Notizen, die als Bild ans Ticket gehen. *M*
6. **Dreispaltige Ansicht für Kund:innen** – Kundenliste | Kundenbereiche (Termine, Tickets, Belege, IT) | Eintrag; nutzt die Breite des großen iPads besser. *M*
7. **Zeiger-Effekte** – Hover-Hervorhebung für Kacheln und Knöpfe bei Trackpad oder Maus (`hoverEffect`). *S*
8. **Kalenderansicht für Termine** – Woche als Raster wie in cs.ERP am Computer, im Querformat statt der Liste. *L*

## watchOS

1. **Komplikationen** – nächster Einsatz als Zifferblatt-Komplikation (Uhrzeit und Kund:in; rund und rechteckig), aus dem bestehenden Widget-Code (WidgetKit für watchOS). *S*
2. **Smart Stack** – das Widget „Nächster Einsatz“ erscheint vor dem Termin automatisch oben im Smart Stack (Relevanz). *S*
3. **Einchecken per Benachrichtigung** – Mitteilung bei Ankunft am Einsatzort mit Knöpfen „Einchecken“ und „Später“, ohne die App zu öffnen. *S*
4. **„Ich verspäte mich“ auf der Uhr** – Auswahl 10/15/30 Minuten direkt im Termin; geht über das iPhone oder direkt über WLAN/Mobilfunk. *S*
5. **Doppeltipp-Geste** – auf neuen Uhren löst Doppeltipp die Hauptaktion des Einsatzes aus (Einchecken bzw. Auschecken; `handGestureShortcut`). *S*
6. **Arbeitszeit am Handgelenk** – laufende Dauer seit dem Einchecken als großer Zähler mit dezenter Erinnerung nach der geplanten Dauer. *S*
7. **Diktat für Arbeitsnotizen** – beim Auschecken die erledigten Arbeiten per Diktat erfassen; das iPhone übernimmt sie in den Leistungsnachweis. *M*
8. **Eigenständige Uhr** – Termine der nächsten Tage auf der Uhr zwischenspeichern, damit sie auch ohne iPhone in der Nähe angezeigt werden (Einchecken landet in einer Warteschlange). *M*
