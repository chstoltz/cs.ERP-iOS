#!/usr/bin/env bash
# Baut beide Apps unsigniert auf einem Mac, der per SSH erreichbar ist, und holt sie zum Signieren hierher.
#
#   tools/mac.sh BUILDNUMMER     Mac: $CSERP_MAC (Std. macswarm); danach tools/release.sh ma|it build/unsigned/<App>-unsigned.zip
#
# Übertragen wird nur der Stand im Git (HEAD), nie Schlüssel oder Zertifikate. Auf dem Mac bleibt nichts liegen.
set -euo pipefail
[[ "${1:-}" =~ ^[0-9]+$ ]] || { sed -n '4,6p' "$0" >&2; exit 2; }
cd "$(dirname "$0")/.."
[[ -z "$(git status --porcelain)" ]] || { echo "Erst committen: gebaut wird HEAD." >&2; exit 1; }
MAC=(ssh -o BatchMode=yes -o ServerAliveInterval=20 "${CSERP_MAC:-macswarm}")
DIR=workspace/cs-erp-release
mkdir -p build/unsigned
trap '"${MAC[@]}" "rm -rf ~/$DIR"' EXIT
git archive HEAD | "${MAC[@]}" "rm -rf ~/$DIR && mkdir -p ~/$DIR/src && tar -x -C ~/$DIR/src"
bau() {
    "${MAC[@]}" "cd ~/$DIR/src && xcodebuild -project CsErp.xcodeproj -scheme $1 -configuration Release -destination 'generic/platform=iOS' \
        -derivedDataPath ~/$DIR/dd-$1 CODE_SIGNING_ALLOWED=NO CURRENT_PROJECT_VERSION=$2 build > ~/$DIR/$1.log 2>&1 \
        || { grep -E 'error:|BUILD ' ~/$DIR/$1.log | head -30; exit 1; }
        mkdir -p ~/$DIR/arch-$1/Products/Applications && cp -R ~/$DIR/dd-$1/Build/Products/Release-iphoneos/$1.app ~/$DIR/arch-$1/Products/Applications/ \
        && CI_ARCHIVE_PATH=\$HOME/$DIR/arch-$1 sh ci_scripts/ci_post_xcodebuild.sh >&2 \
        && cd ~/$DIR/arch-$1/Products/Applications && ditto -c -k --keepParent $1.app ~/$DIR/$1.zip" || return 1
    "${MAC[@]}" "cat ~/$DIR/$1.zip" > "build/unsigned/$1-unsigned.zip"
    unzip -tq "build/unsigned/$1-unsigned.zip"
}
bau CsErpMA "$1" & a=$!
bau CsErpPortal "$1" & b=$!
ok=0; wait $a || ok=1; wait $b || ok=1
exit $ok
