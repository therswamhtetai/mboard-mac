#!/usr/bin/env bash
# Checks for or guides creation of a persistent local self-signed code-signing
# certificate ("MBoard Local Dev") so Microphone & Accessibility permissions
# survive rebuilds without an Apple Developer account.

set -euo pipefail

CERT_NAME="MBoard Local Dev"

if security find-identity -v -p codesigning | grep -Fq "\"$CERT_NAME\""; then
  echo "Found existing code-signing identity: $CERT_NAME"
  security find-identity -v -p codesigning | grep -F "\"$CERT_NAME\""
  exit 0
fi

TMPDIR_CERT=$(mktemp -d)
trap 'rm -rf "$TMPDIR_CERT"' EXIT

cat > "$TMPDIR_CERT/cert.cfg" <<'EOF'
[ req ]
default_bits       = 2048
distinguished_name = req_distinguished_name
x509_extensions    = v3_codesign
prompt             = no

[ req_distinguished_name ]
CN = MBoard Local Dev

[ v3_codesign ]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
EOF

openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$TMPDIR_CERT/key.pem" \
  -out "$TMPDIR_CERT/cert.pem" \
  -days 3650 \
  -config "$TMPDIR_CERT/cert.cfg" >/dev/null 2>&1

openssl pkcs12 -export \
  -inkey "$TMPDIR_CERT/key.pem" \
  -in "$TMPDIR_CERT/cert.pem" \
  -out "$TMPDIR_CERT/mboard-local.p12" \
  -passout pass:mboard >/dev/null 2>&1

LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
security import "$TMPDIR_CERT/mboard-local.p12" -k "$LOGIN_KEYCHAIN" -P mboard -T /usr/bin/codesign || true
security add-trusted-cert -d -r trustRoot -k "$LOGIN_KEYCHAIN" "$TMPDIR_CERT/cert.pem" || true

if security find-identity -v -p codesigning | grep -Fq "\"$CERT_NAME\""; then
  echo "Created and verified persistent local signing identity: $CERT_NAME"
  exit 0
fi

cat <<'MSG'
Note: macOS requires interactive Keychain authorization to trust a new code-signing root certificate.
You can create one in 30 seconds in Keychain Access:
  1. Open Keychain Access -> Certificate Assistant -> Create a Certificate...
  2. Name: MBoard Local Dev
     Identity Type: Self-Signed Root
     Certificate Type: Code Signing
  3. Click Create, then re-run: bash Scripts/build-and-install.sh
Until then, builds fall back to ad-hoc signing (-).
MSG
exit 0
