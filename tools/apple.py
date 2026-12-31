#!/usr/bin/env python3
"""Richtet das Apple-Konto über die App Store Connect API ein: App-Kennungen, Berechtigungen, App-Name, interne Testgruppe.

    tools/apple.py             fehlende Kennungen und Berechtigungen anlegen, cs.ERP MA benennen, Testgruppen
    tools/apple.py --zeigen    nur anzeigen, was fehlt
    tools/apple.py --profile   zusätzlich Profile erzeugen; nur für den Reserveweg über GitHub, Xcode Cloud signiert selbst

Beliebig oft aufrufbar; Vorhandenes bleibt, gelöscht wird nichts. Nur auf der Webseite möglich (docs/Apple-Konto.md, Abschnitt 5): die
App-Gruppe anlegen und zuordnen, die App cs.ERP anlegen, die Datenschutzangaben. Benötigt dieselben Zugangsdaten wie tools/upload.py.
"""
import base64
import plistlib
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from upload import SIGN, Asc  # noqa: E402

GROUP = "group.it.erpel.fruit"
# Kennung → (Name des Profils, Berechtigungen)
IDS = {
    "it.erpel.fruit": ("cs.ERP MA", ["PUSH_NOTIFICATIONS", "USERNOTIFICATIONS_TIMESENSITIVE", "APP_GROUPS"]),
    "it.erpel.fruit.widget": ("cs.ERP MA Widget", []),  # Profil von vor der Trennung, bleibt
    "it.erpel.fruit.share": ("cs.ERP MA Teilen", []),
    "it.erpel.fruit.fileprovider": ("cs.ERP MA Dateien", ["APP_GROUPS"]),
    "it.erpel.fruit.watchkitapp": ("cs.ERP MA Uhr", []),
    "it.erpel.fruit.watchkitapp.widget": ("cs.ERP MA Komplikation", []),
    "it.erpel.portal": ("cs.ERP", ["PUSH_NOTIFICATIONS"]),
    "it.erpel.portal.widget": ("cs.ERP Widget", []),
    "it.erpel.portal.watchkitapp": ("cs.ERP Uhr", []),
    "it.erpel.portal.watchkitapp.widget": ("cs.ERP Komplikation", []),
}
APPS = {"it.erpel.fruit": "cs.ERP MA", "it.erpel.portal": "cs.ERP"}


def groups_in(path):
    """App-Gruppen, die ein gespeichertes Profil erlaubt."""
    raw = subprocess.run(["openssl", "smime", "-inform", "DER", "-verify", "-noverify", "-in", str(path)], capture_output=True).stdout
    return plistlib.loads(raw)["Entitlements"].get("com.apple.security.application-groups", []) if raw else []


def main():
    show = sys.argv[1:] == ["--zeigen"]
    profiles_too = sys.argv[1:] == ["--profile"]
    if sys.argv[1:] and not show and not profiles_too:
        sys.exit(__doc__)
    asc = Asc()
    known = {b["attributes"]["identifier"]: b["id"] for b in asc.call("GET", "/bundleIds", limit=200)["data"]}
    for ident, (name, caps) in IDS.items():
        if ident not in known:
            print(f"Kennung {ident} " + ("fehlt" if show else "angelegt"))
            if show:
                continue
            known[ident] = asc.call("POST", "/bundleIds", {"data": {"type": "bundleIds", "attributes": {
                "identifier": ident, "name": name, "platform": "IOS"}}})["data"]["id"]
        have = {c["attributes"]["capabilityType"] for c in asc.call("GET", f"/bundleIds/{known[ident]}/bundleIdCapabilities")["data"]}
        for cap in caps:
            if cap not in have:
                print(f"{ident}: {cap} " + ("fehlt" if show else "eingeschaltet"))
                if not show:
                    asc.call("POST", "/bundleIdCapabilities", {"data": {"type": "bundleIdCapabilities", "attributes": {"capabilityType": cap},
                             "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": known[ident]}}}}})

    apps = {a["attributes"]["bundleId"]: a for a in asc.call("GET", "/apps", limit=200)["data"]}
    for ident, name in APPS.items():
        if ident not in apps:
            print(f"App {name} ({ident}) fehlt in App Store Connect – nur auf der Webseite anzulegen")
            continue
        app = apps[ident]["id"]
        for info in asc.call("GET", f"/apps/{app}/appInfos")["data"]:
            if info["attributes"].get("state") != "PREPARE_FOR_SUBMISSION":
                continue
            for loc in asc.call("GET", f"/appInfos/{info['id']}/appInfoLocalizations")["data"]:
                # Nur die bisherige App umbenennen; ein abweichender Name von cs.ERP ist Absicht (falls vergeben)
                if ident == "it.erpel.fruit" and loc["attributes"]["name"] != name:
                    print(f"App {loc['attributes']['name']} → {name}" + (" (offen)" if show else ""))
                    if not show:
                        asc.call("PATCH", f"/appInfoLocalizations/{loc['id']}", {"data": {"type": "appInfoLocalizations", "id": loc["id"],
                                 "attributes": {"name": name}}})
        if not any(g["attributes"]["isInternalGroup"] for g in asc.call("GET", f"/apps/{app}/betaGroups")["data"]):
            print(f"{name}: interne Testgruppe " + ("fehlt" if show else "angelegt"))
            if not show:
                asc.call("POST", "/betaGroups", {"data": {"type": "betaGroups", "attributes": {"name": "Tester", "isInternalGroup": True,
                         "hasAccessToAllBuilds": True}, "relationships": {"app": {"data": {"type": "apps", "id": app}}}}})

    if not profiles_too:
        return
    for ident, (name, caps) in IDS.items():
        # Ein Profil enthält nur, was beim Erzeugen zugeordnet war: ohne Gruppe unbrauchbar, dann unter neuem Namen noch einmal
        out = SIGN / (ident.replace(".", "") + ".mobileprovision")
        profiles = [p["attributes"] for p in asc.call("GET", f"/bundleIds/{known[ident]}/profiles", limit=50)["data"]]
        active = {base64.b64decode(p["profileContent"]) for p in profiles if p["profileState"] == "ACTIVE" and p["profileType"] == "IOS_APP_STORE"}
        if out.exists() and out.read_bytes() in active and ("APP_GROUPS" not in caps or GROUP in groups_in(out)):
            continue
        print(f"{ident}: Profil wird erzeugt")
        taken = {p["name"] for p in profiles}
        label, n = name, 2
        while f"{label} App Store" in taken:
            label, n = f"{name} {n}", n + 1
        subprocess.run([sys.executable, str(Path(__file__).with_name("profile.py")), ident, label], check=True)
        if "APP_GROUPS" in caps and GROUP not in groups_in(out):
            print(f"  Die App-Gruppe {GROUP} ist {ident} noch nicht zugeordnet (Webseite, Abschnitt 5); danach erneut aufrufen")


if __name__ == "__main__":
    main()
