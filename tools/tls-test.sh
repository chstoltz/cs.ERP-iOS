#!/usr/bin/env bash
# Auf dem Mac: Logiktests samt TLS und STARTTLS gegen openssl auf 127.0.0.1 (unter Linux genügt `swift test --package-path CsKit`)
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$T"' EXIT
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$T/k" -out "$T/c" -days 2 -subj /CN=localhost 2>/dev/null
port=24430; i=0
for k in "" smtp imap pop3; do
    # shellcheck disable=SC2086 – ohne Dienst kein zweites Argument
    python3 tools/tls-test.py "$T" $((port + i)) "$k" & i=$((i + 1))
done
sleep 1
# Das Python von Apple (LibreSSL) bietet höchstens TLS 1.2; die Logiktests rechnen mit deutscher Zeit
TLS_TOP=$(python3 -c 'import ssl; print("TLSv1.3" if ssl.HAS_TLSv1_3 else "TLSv1.2")')
export TLS_TOP TLS_PORT=$port TZ=Europe/Berlin
swift test --package-path CsKit "$@"
