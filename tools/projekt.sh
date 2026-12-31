#!/usr/bin/env bash
# Erzeugt CsErp.xcodeproj samt Info.plist und Berechtigungen aus project.yml (vorher die Version aus RELEASE).
#
#   tools/projekt.sh            erzeugen – nach jeder Änderung an project.yml, RELEASE oder neuen, umbenannten, gelöschten Dateien
#   tools/projekt.sh --pruefen  zusätzlich melden, wenn das Ergebnis nicht dem Stand im Git entspricht
#
# Das Projekt liegt im Git, weil Xcode Cloud ein dauerhaft vorhandenes Projekt verlangt. Nie in Xcode von Hand ändern.
# Läuft unter Linux und macOS. XcodeGen 2.49.1: $XCODEGEN, PATH oder $CSERP_WERKZEUGE/xcodegen (unter Linux gebaut mit
# `swift build -c release --product xcodegen`; der Ordner SettingPresets gehört daneben).
set -euo pipefail
cd "$(dirname "$0")/.."
werkzeuge="${CSERP_WERKZEUGE:-/nonexistent}"
x=${XCODEGEN:-$(command -v xcodegen || echo "$werkzeuge/xcodegen/xcodegen")}
[[ -x "$x" ]] || { echo "XcodeGen fehlt: $x" >&2; exit 1; }
[[ -d "$werkzeuge/swift/usr/bin" ]] && PATH="$werkzeuge/swift/usr/bin:$PATH"

tools/version.sh
"$x" generate --quiet
grep -q 'LD_RUNPATH_SEARCH_PATHS' CsErp.xcodeproj/project.pbxproj || { echo "XcodeGen findet SettingPresets nicht" >&2; exit 1; }

if [[ "${1:-}" == --pruefen ]]; then
    offen=$(git status --porcelain -- CsErp.xcodeproj project.yml '*Info.plist' '*.entitlements')
    [[ -z "$offen" ]] || { echo "Nicht im Git:"; echo "$offen"; exit 1; }
    echo "Projekt ist aktuell"
fi
