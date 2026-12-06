#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SIGN_DIR="$ROOT_DIR/HarmonyOS/signing"
CRED_FILE="$SIGN_DIR/credentials.local.txt"

TOOL_HOME="${TOOL_HOME:-$HOME/ohos-sdk/command-line-tools}"
DEVECO_SDK_HOME="${DEVECO_SDK_HOME:-$TOOL_HOME/sdk}"
JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home}"
export PATH="$JAVA_HOME/bin:$TOOL_HOME/bin:$DEVECO_SDK_HOME/default/openharmony/toolchains:$PATH"

SIGN_TOOL="$DEVECO_SDK_HOME/default/openharmony/toolchains/lib/hap-sign-tool.jar"
IN_HAP="${1:-$ROOT_DIR/HarmonyOS/entry/build/default/outputs/default/entry-default-unsigned.hap}"
OUT_HAP="${2:-$ROOT_DIR/build-artifacts/harmonyos-v1.0.53/Xboxpad-1.0.53-signed.hap}"

if [ ! -f "$CRED_FILE" ]; then
  echo "ERROR: Missing $CRED_FILE" >&2
  exit 1
fi
# shellcheck disable=SC1090
source "$CRED_FILE"

CER_FILE="${CER_FILE:-$(ls "$SIGN_DIR"/*.cer 2>/dev/null | head -n 1 || true)}"
P7B_FILE="${P7B_FILE:-$(ls "$SIGN_DIR"/*.p7b 2>/dev/null | head -n 1 || true)}"

if [ -z "$CER_FILE" ] || [ ! -f "$CER_FILE" ]; then
  echo "ERROR: No .cer certificate found in $SIGN_DIR" >&2
  echo "Please upload $CSR_FILE to Huawei AGC and place the downloaded .cer into $SIGN_DIR/" >&2
  exit 1
fi
if [ -z "$P7B_FILE" ] || [ ! -f "$P7B_FILE" ]; then
  echo "ERROR: No .p7b profile found in $SIGN_DIR" >&2
  echo "Please download the com.xbox.pad .p7b Profile from Huawei AGC into $SIGN_DIR/" >&2
  exit 1
fi
if [ ! -f "$IN_HAP" ]; then
  echo "ERROR: Input HAP not found: $IN_HAP" >&2
  exit 1
fi

mkdir -p "$(dirname "$OUT_HAP")"

echo "==> HarmonyOS AGC Public Key SHA-256 fingerprint (for AGC -> App Info -> SHA256 Public Key Fingerprint):"
python3 - "$CER_FILE" <<'PY'
import base64, hashlib, re, subprocess, sys
path = sys.argv[1]
with open(path, "rb") as f:
    raw = f.read()
text = raw.decode("utf-8", errors="ignore")
blocks = re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", text, re.S)
if blocks:
    leaf = blocks[-1].encode()
    pub_pem = subprocess.check_output(["openssl", "x509", "-pubkey", "-noout"], input=leaf)
else:
    pub_pem = subprocess.check_output(["openssl", "x509", "-inform", "DER", "-in", path, "-pubkey", "-noout"])
pub_der = subprocess.check_output(["openssl", "pkey", "-pubin", "-outform", "DER"], input=pub_pem)
ec65 = pub_der[-65:]
fp = hashlib.sha256(base64.b64encode(ec65)).hexdigest().upper()
print(":".join(fp[i:i+2] for i in range(0, len(fp), 2)))
PY

echo "==> Signing HAP with hap-sign-tool.jar..."
java -jar "$SIGN_TOOL" sign-app \
  -keyAlias "$KEY_ALIAS" \
  -signAlg "$SIGN_ALG" \
  -mode localSign \
  -appCertFile "$CER_FILE" \
  -profileFile "$P7B_FILE" \
  -inFile "$IN_HAP" \
  -keystoreFile "$KEYSTORE" \
  -outFile "$OUT_HAP" \
  -keyPwd "$KEY_PASS" \
  -keystorePwd "$STORE_PASS" \
  -signCode 1

echo "==> Signed HAP ready: $OUT_HAP"
ls -lh "$OUT_HAP"
