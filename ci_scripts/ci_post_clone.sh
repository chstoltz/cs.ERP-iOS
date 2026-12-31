#!/bin/sh
# Xcode Cloud, gleich nach dem Klonen: Das Xcode-Projekt im Git muss zur Version in RELEASE passen (tools/projekt.sh).
set -eu
cd "$(dirname "$0")/.."
release=$(head -1 RELEASE | tr -d '[:space:]')
grep -qF "CSERP_VERSION = \"$release\";" CsErp.xcodeproj/project.pbxproj || {
    echo "Das Xcode-Projekt ist nicht auf dem Stand von RELEASE ($release). Bitte tools/projekt.sh ausführen und committen."
    exit 1
}
echo "cs.ERP $release, Workflow ${CI_WORKFLOW:-?}, Build ${CI_BUILD_NUMBER:-?}"
