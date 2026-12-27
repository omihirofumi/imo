#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="Imo Local Code Signing"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "${CERT_NAME}"; then
  echo "Certificate '${CERT_NAME}' is already configured"
  exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

OPENSSL_CFG="${TMP_DIR}/cert.cnf"
KEY_PATH="${TMP_DIR}/key.pem"
CERT_PATH="${TMP_DIR}/cert.pem"
P12_PATH="${TMP_DIR}/cert.p12"
P12_PASS="$(uuidgen)"

cat > "${OPENSSL_CFG}" <<EOF
[req]
distinguished_name = dn
x509_extensions = v3_codesign
prompt = no

[dn]
CN = ${CERT_NAME}

[v3_codesign]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "${KEY_PATH}" \
  -out "${CERT_PATH}" \
  -days 3650 \
  -config "${OPENSSL_CFG}" >/dev/null 2>&1

/usr/bin/openssl pkcs12 -export \
  -inkey "${KEY_PATH}" \
  -in "${CERT_PATH}" \
  -out "${P12_PATH}" \
  -passout "pass:${P12_PASS}" >/dev/null 2>&1

security import "${P12_PATH}" \
  -k "${KEYCHAIN}" \
  -P "${P12_PASS}" \
  -T /usr/bin/codesign >/dev/null

echo "Trusting '${CERT_NAME}' for code signing (macOS may prompt for your login password)..."
security add-trusted-cert \
  -r trustRoot \
  -p codeSign \
  -k "${KEYCHAIN}" \
  "${CERT_PATH}"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "${CERT_NAME}"; then
  echo "Configured '${CERT_NAME}' successfully. Rebuild and install with 'make install'."
else
  echo "Certificate imported, but not yet listed as a valid code-signing identity." >&2
  exit 1
fi
