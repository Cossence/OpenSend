#!/bin/bash
# Creates a self-signed "OpenSend Local Signing" certificate in your login
# keychain, so builds made on this Mac keep the same signature and macOS
# remembers OpenSend's folder permissions between rebuilds. Only for building
# on your own Mac; releases are signed with a Developer ID instead.
# Remove it any time in Keychain Access (search "OpenSend Local Signing").
set -euo pipefail
NAME="OpenSend Local Signing"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then echo "Already set up."; exit 0; fi
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cfg" <<CFG
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CFG
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cfg" 2>/dev/null
openssl pkcs12 -export -legacy -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$TMP/id.p12" -passout pass:opensend 2>/dev/null \
  || openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$TMP/id.p12" -passout pass:opensend
security import "$TMP/id.p12" -k ~/Library/Keychains/login.keychain-db -P opensend -T /usr/bin/codesign
echo "Created \"$NAME\". scripts/build-app.sh will use it from now on."
echo "macOS asks once more for each folder after the first signed build, then remembers."
