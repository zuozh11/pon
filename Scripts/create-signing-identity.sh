#!/bin/bash
# Create the local identity once. Do not rotate it on subsequent builds.
set -euo pipefail
umask 077
identity='Zuozhi Local Signing'
keychain="$HOME/Library/Keychains/login.keychain-db"
if security find-certificate -c "$identity" "$keychain" >/dev/null 2>&1; then
  echo "已有 ${identity}，保留现有证书。"
  exit 0
fi
tmp="$(mktemp -d "${TMPDIR:-/tmp}/pull-signing.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/config" <<CONFIG
[req]
prompt = no
distinguished_name = name
x509_extensions = ext
[name]
CN = $identity
[ext]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CONFIG
password="$(/usr/bin/openssl rand -hex 32)"
/usr/bin/openssl req -x509 -newkey rsa:3072 -sha256 -days 3650 \
  -keyout "$tmp/key" -out "$tmp/cert" -config "$tmp/config" -passout fd:3 3<<<"$password"
/usr/bin/openssl pkcs12 -export -inkey "$tmp/key" -in "$tmp/cert" \
  -name "$identity" -passin fd:3 -passout fd:4 -out "$tmp/identity.p12" \
  -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 3<<<"$password" 4<<<"$password"
security import "$tmp/identity.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign
security find-certificate -c "$identity" -Z "$keychain" | grep '^SHA-256 hash:'
