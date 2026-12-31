#!/usr/bin/env bash
# Überträgt die Version aus RELEASE nach project.yml – vor `xcodegen generate` ausführen.
# Ab 2027: Hauptrelease.Featurerelease.Bugfixrelease, ein Hotfix als „-HF<n>“ (1.0.0, 1.0.1-HF1). Apple erlaubt nur drei Zahlen:
# MARKETING_VERSION = 1.0.1, ein Hotfix unterscheidet sich bei Apple durch die höhere Buildnummer; die vollständige Version
# zeigt die App unter Einstellungen. Bis Ende 2026: JJJJ.MM[.X][.Y][-beta] → JJJJ.M.X.
set -euo pipefail
cd "$(dirname "$0")/.."
release=$(head -1 RELEASE | tr -d '[:space:]')
if [[ $release =~ ^([1-9][0-9]{0,2}\.[0-9]{1,3}\.[0-9]{1,3})(-HF[1-9][0-9]{0,2})?$ ]]; then
  apple=${BASH_REMATCH[1]}
elif [[ $release =~ ^([0-9]{4})\.([0-9]{2})(\.([0-9]+))?(\.([0-9]+))?(-beta)?$ ]]; then
  apple="${BASH_REMATCH[1]}.$((10#${BASH_REMATCH[2]})).${BASH_REMATCH[4]:-0}"
else
  echo "RELEASE hat kein gültiges Format: '$release'" >&2; exit 1
fi
sed -i.bak -E "s/^( *MARKETING_VERSION: ).*/\1\"$apple\"/; s/^( *CSERP_VERSION: ).*/\1\"$release\"/" project.yml
rm -f project.yml.bak
echo "$release → $apple"
