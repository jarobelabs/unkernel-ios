#!/usr/bin/env bash
# Mint the CI signing PEM bundle and set it as the SIGNING_CERT_BUNDLE_BASE64
# repo secret.
#
# WHY THIS EXISTS
#
# The org's Mac mini runner is a LaunchAgent whose login keychain is locked, so
# `codesign` cannot reach any identity stored there. Cloud signing
# (-allowProvisioningUpdates) still mints a certificate on every publish but has
# nowhere usable to install it, so the archive fails with "User interaction is
# not allowed" / "No profiles for '<bundle-id>' were found" — and each failed run
# burns a slot against Apple's per-team certificate cap. The fix is to import
# long-lived identities into an isolated keychain in the job, which means CI needs
# them as a secret.
#
# WHY A PEM BUNDLE AND NOT A .p12
#
# Two identities are required: Apple Development for `xcodebuild archive`, and
# Apple Distribution for `-exportArchive` re-signing. A .p12 cannot carry two
# private keys — `openssl pkcs12 -export` silently keeps only the first and
# reports no error. `security import` reads every key and certificate out of a
# PEM, so the bundle is a PEM. The WWDR G3 intermediate is bundled too, because
# the job restricts the keychain search list to its own keychain and the chain
# therefore has to be self-contained.
#
# Certificates are minted from LOCALLY generated keys via the App Store Connect
# API — no keychain GUI prompt, fully scriptable, and it never touches the
# developer's personal identities.
#
# USAGE
#
#   ASC_KEY_ID=XXXXXXXXXX \
#   ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx \
#   ASC_KEY_PATH=~/.appstoreconnect/private_keys/AuthKey_XXXXXXXXXX.p8 \
#   scripts/mint-ci-signing-bundle.sh
#
# The issuer ID is in App Store Connect -> Users and Access -> Integrations ->
# Team Keys, shown above the key list. The API key must have the App Manager
# role; Viewer/Developer authenticate fine but cannot create certificates.
set -euo pipefail

REPO="${REPO:-jarobelabs/unkernel-ios}"
: "${ASC_KEY_ID:?set ASC_KEY_ID}"
: "${ASC_ISSUER_ID:?set ASC_ISSUER_ID}"
ASC_KEY_PATH="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8}"
[[ -f "$ASC_KEY_PATH" ]] || { echo "no .p8 at $ASC_KEY_PATH" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"

# A throwaway venv rather than `pip install` into the system interpreter:
# Homebrew's Python is externally managed (PEP 668) and refuses the install.
PY_BIN=python3
if ! python3 -c 'import jwt' 2>/dev/null; then
  python3 -m venv "$WORK/.venv"
  "$WORK/.venv/bin/pip" install --quiet pyjwt cryptography
  PY_BIN="$WORK/.venv/bin/python"
fi

token() {
  ASC_KEY_ID="$ASC_KEY_ID" ASC_ISSUER_ID="$ASC_ISSUER_ID" ASC_KEY_PATH="$ASC_KEY_PATH" \
  "$PY_BIN" - <<'PY'
import os, time, jwt
print(jwt.encode(
    {"iss": os.environ["ASC_ISSUER_ID"], "exp": int(time.time()) + 600,
     "aud": "appstoreconnect-v1"},
    open(os.environ["ASC_KEY_PATH"]).read(), algorithm="ES256",
    headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"}))
PY
}
JWT="$(token)"

for TYPE in DEVELOPMENT DISTRIBUTION; do
  openssl genrsa -out "$TYPE.key" 2048 2>/dev/null
  openssl req -new -key "$TYPE.key" -out "$TYPE.csr" \
    -subj "/CN=Unkernel CI $TYPE/O=Jarobe Labs/C=US"

  CSR="$(tr -d '\n' < "$TYPE.csr")" TYPE="$TYPE" python3 - > "$TYPE.json" <<'PY'
import json, os
print(json.dumps({"data": {"type": "certificates", "attributes": {
    "certificateType": os.environ["TYPE"], "csrContent": os.environ["CSR"]}}}))
PY

  HTTP="$(curl -sS -o "$TYPE.resp" -w '%{http_code}' \
    -X POST https://api.appstoreconnect.apple.com/v1/certificates \
    -H "Authorization: Bearer $JWT" -H "Content-Type: application/json" \
    --data @"$TYPE.json")"
  if [[ "$HTTP" != "201" ]]; then
    echo "certificate request failed for $TYPE (HTTP $HTTP):" >&2
    cat "$TYPE.resp" >&2
    exit 1
  fi

  python3 -c "
import base64, json, sys
d = json.load(open('$TYPE.resp'))
open('$TYPE.cer','wb').write(base64.b64decode(d['data']['attributes']['certificateContent']))
"
  openssl x509 -inform DER -in "$TYPE.cer" -out "$TYPE.pem"
  echo "minted $TYPE certificate"
done

curl -sSO https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer
openssl x509 -inform DER -in AppleWWDRCAG3.cer -out wwdr.pem

cat DEVELOPMENT.key DEVELOPMENT.pem DISTRIBUTION.key DISTRIBUTION.pem wwdr.pem > bundle.pem

# Verify before shipping: the whole point of the PEM is two private keys, so a
# bundle that imports only one is broken in exactly the way a .p12 would be.
KC="$WORK/verify.keychain-db"
security create-keychain -p verifypass "$KC"
security unlock-keychain -p verifypass "$KC"
security import bundle.pem -k "$KC" -T /usr/bin/codesign -A
FOUND="$(security find-identity -v -p codesigning "$KC" | grep -c 'valid identities found' >/dev/null 2>&1 && \
         security find-identity -v -p codesigning "$KC" | tail -1 | grep -oE '^ *[0-9]+' || echo 0)"
security find-identity -v -p codesigning "$KC"
COUNT="$(security find-identity -v -p codesigning "$KC" | grep -cE '^\s+[0-9]+\)' || true)"
security delete-keychain "$KC"
if [[ "${COUNT:-0}" -lt 2 ]]; then
  echo "expected 2 codesigning identities in the bundle, found ${COUNT:-0}" >&2
  exit 1
fi

base64 -i bundle.pem | tr -d '\n' | gh secret set SIGNING_CERT_BUNDLE_BASE64 --repo "$REPO"
echo "SIGNING_CERT_BUNDLE_BASE64 set on $REPO (2 identities verified)"
