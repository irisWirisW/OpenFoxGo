#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# OpenFoxGo One-Line Installer for macOS 26+
#
# Automatically tries GitHub directly first, then falls back to domestic GitHub
# proxy mirrors when direct connectivity is unavailable.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/irisWirisW/OpenFoxGo/main/scripts/install.sh | bash
# =============================================================================

REPO="irisWirisW/OpenFoxGo"
APP_NAME="OpenFoxGo.app"
INSTALL_DIR="/Applications"
PROXIES=(
    "https://ghfast.top/"
    "https://gh-proxy.com/"
    "https://ghproxy.net/"
)

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: OpenFoxGo only supports macOS." >&2
    exit 1
fi

MACOS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
if [[ "${MACOS_MAJOR:-0}" -lt 26 ]]; then
    echo "Error: OpenFoxGo requires macOS 26.0 or later (detected $(sw_vers -productVersion))." >&2
    exit 1
fi

ARCH="$(uname -m)"
if [[ "$ARCH" != "arm64" ]]; then
    echo "Error: Prebuilt releases target Apple Silicon (arm64). On Intel Macs, please build from source." >&2
    exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/openfoxgo-install.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

# 1. Fetch release metadata (GitHub API -> GitHub direct latest.json -> domestic proxy mirrors)
RELEASE_JSON_FILE="$TMP_DIR/release.json"
MANIFEST_URL="https://github.com/${REPO}/releases/latest/download/latest.json"
ACTIVE_PROXY=""

echo "==> Fetching latest OpenFoxGo release info (${REPO})..."
if curl -fsSL --connect-timeout 10 --max-time 20 "https://api.github.com/repos/${REPO}/releases/latest" -o "$RELEASE_JSON_FILE" 2>/dev/null; then
    echo "==> Connected directly to GitHub API."
elif curl -fsSL --connect-timeout 10 --max-time 20 "$MANIFEST_URL" -o "$RELEASE_JSON_FILE" 2>/dev/null; then
    echo "==> Connected directly to GitHub Releases."
else
    echo "==> Direct GitHub connection failed; trying domestic acceleration proxies..."
    for PROXY in "${PROXIES[@]}"; do
        echo "    Trying ${PROXY}..."
        if curl -fsSL --connect-timeout 10 --max-time 20 "${PROXY}${MANIFEST_URL}" -o "$RELEASE_JSON_FILE" 2>/dev/null; then
            ACTIVE_PROXY="$PROXY"
            echo "==> Connected via ${PROXY}"
            break
        fi
    done
fi

if [[ ! -s "$RELEASE_JSON_FILE" ]]; then
    echo "Error: 无法连接 GitHub 及内置加速节点获取最新版本信息，请检查网络或稍后重试。" >&2
    exit 1
fi

read -r TAG_NAME ASSET_NAME DOWNLOAD_URL SUMS_URL < <(
    python3 - "$RELEASE_JSON_FILE" <<'PY'
import json, sys

with open(sys.argv[1], "r", encoding="utf-8") as fh:
    data = json.load(fh)

tag = data.get("tag_name", "latest")
zip_name = ""
zip_url = ""
sums_url = ""

for asset in data.get("assets", []):
    name = asset.get("name", "")
    url = asset.get("browser_download_url", "")
    if name.endswith("-macOS-arm64.zip") and not zip_url:
        zip_name = name
        zip_url = url
    elif name == "SHA256SUMS.txt" and not sums_url:
        sums_url = url

print(tag, zip_name or "-", zip_url or "-", sums_url or "-")
PY
)

if [[ "$DOWNLOAD_URL" == "-" || -z "$DOWNLOAD_URL" ]]; then
    echo "Error: Could not find a macOS arm64 .zip asset in release ${TAG_NAME}." >&2
    echo "Please check https://github.com/${REPO}/releases" >&2
    exit 1
fi

download_with_fallback() {
    local canonical_url="$1"
    local dest_file="$2"
    local show_progress="$3"
    local curl_args=(-fL --connect-timeout 12)
    if [[ "$show_progress" == "1" ]]; then
        curl_args+=(--progress-bar)
    else
        curl_args+=(-sS)
    fi

    local candidates=()
    if [[ -n "$ACTIVE_PROXY" ]]; then
        candidates+=("${ACTIVE_PROXY}${canonical_url}")
        for PROXY in "${PROXIES[@]}"; do
            if [[ "$PROXY" != "$ACTIVE_PROXY" ]]; then
                candidates+=("${PROXY}${canonical_url}")
            fi
        done
        candidates+=("$canonical_url")
    else
        candidates+=("$canonical_url")
        for PROXY in "${PROXIES[@]}"; do
            candidates+=("${PROXY}${canonical_url}")
        done
    fi

    for URL in "${candidates[@]}"; do
        rm -f "$dest_file"
        if curl "${curl_args[@]}" "$URL" -o "$dest_file"; then
            return 0
        fi
        echo "    Source failed, switching to next fallback..." >&2
    done
    return 1
}

ZIP_FILE="$TMP_DIR/OpenFoxGo.zip"
echo "==> Downloading OpenFoxGo ${TAG_NAME}..."
if ! download_with_fallback "$DOWNLOAD_URL" "$ZIP_FILE" 1; then
    echo "Error: 无法连接 GitHub 及内置加速节点下载安装包，请检查网络或稍后重试。" >&2
    exit 1
fi

if [[ "$SUMS_URL" != "-" && -n "$SUMS_URL" ]]; then
    SUMS_FILE="$TMP_DIR/SHA256SUMS.txt"
    echo "==> Verifying SHA-256 checksum..."
    if download_with_fallback "$SUMS_URL" "$SUMS_FILE" 0; then
        EXPECTED_SHA="$(awk -v name="$ASSET_NAME" '{ f=$2; sub(/^\*/, "", f); sub(/^\.\//, "", f); if (f == name) { print tolower($1); exit } }' "$SUMS_FILE")"
        if [[ -n "$EXPECTED_SHA" ]]; then
            ACTUAL_SHA="$(shasum -a 256 "$ZIP_FILE" | awk '{print tolower($1)}')"
            if [[ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]]; then
                echo "Error: SHA-256 checksum mismatch! Expected ${EXPECTED_SHA}, got ${ACTUAL_SHA}." >&2
                exit 1
            fi
            echo "==> SHA-256 verified."
        fi
    else
        echo "Error: 无法获取 SHA256SUMS.txt 校验文件，已取消安装以保证安全。" >&2
        exit 1
    fi
fi

echo "==> Extracting ${APP_NAME}..."
ditto -x -k "$ZIP_FILE" "$TMP_DIR/extracted"

EXTRACTED_APP="$TMP_DIR/extracted/$APP_NAME"
if [[ ! -d "$EXTRACTED_APP" ]]; then
    echo "Error: ${APP_NAME} not found inside downloaded archive." >&2
    exit 1
fi

# Strip any extended quarantine attributes so Gatekeeper never blocks launch
xattr -cr "$EXTRACTED_APP" 2>/dev/null || true

echo "==> Installing to ${INSTALL_DIR}/${APP_NAME}..."
DEST_APP="${INSTALL_DIR}/${APP_NAME}"
if [[ -w "$INSTALL_DIR" ]]; then
    rm -rf "$DEST_APP"
    mv "$EXTRACTED_APP" "$DEST_APP"
else
    sudo rm -rf "$DEST_APP"
    sudo mv "$EXTRACTED_APP" "$DEST_APP"
fi

echo "==> OpenFoxGo ${TAG_NAME} installed successfully!"
echo "    Launch it from Applications or run: open -a OpenFoxGo"
