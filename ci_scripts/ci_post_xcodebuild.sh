#!/bin/sh
# Xcode Cloud, nach dem Archivieren: Bestandteile vollständig? Fragt die App für Kund:innen wirklich nicht nach dem Standort?
set -eu
[ -n "${CI_ARCHIVE_PATH:-}" ] && [ -d "$CI_ARCHIVE_PATH" ] || exit 0
app=$(find "$CI_ARCHIVE_PATH/Products/Applications" -maxdepth 1 -name '*.app' | head -1)
name=$(basename "$app" .app)
teile="Watch/${name}Watch.app PlugIns/${name}Widget.appex Watch/${name}Watch.app/PlugIns/${name}WatchWidget.appex"
[ "$name" = CsErpMA ] && teile="$teile PlugIns/CsErpMAShare.appex PlugIns/CsErpMAFiles.appex"
for t in $teile; do
    [ -d "$app/$t" ] || { echo "Fehlt im Archiv: $t"; exit 1; }
done
if [ "$name" = CsErpPortal ] && plutil -convert xml1 -o - "$app/Info.plist" | grep -q NSLocation; then
    echo "cs.ERP darf nicht nach dem Standort fragen"
    exit 1
fi
echo "$name: vollständig"
