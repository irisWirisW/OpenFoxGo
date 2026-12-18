#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# Package OpenFoxGo into a standalone macOS 26+ application bundle (OpenFoxGo.app)
#
# Usage:
#   ./scripts/package_app.sh [options]
#
# Options:
#   --arch <arm64|x86_64>       Target architecture (default: arm64)
#   --version <ver>             Set CFBundleShortVersionString (default: 0.1.0)
#   --sign-identity <identity>  Codesign identity (default: "-" for ad-hoc)
#   --zip                       Also create dist/OpenFoxGo-<ver>-macOS-<arch>.zip
#   --dmg                       Also create dist/OpenFoxGo-<ver>-macOS-<arch>.dmg
#   --output-dir <dir>          Output directory (default: ./dist)
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

TARGET_ARCH="arm64"
VERSION="0.1.0"
SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
MAKE_ZIP=0
MAKE_DMG=0
OUTPUT_DIR="$REPO_ROOT/dist"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --arch)
            case "$2" in
                arm64)
                    TARGET_ARCH="arm64"
                    ;;
                x86|x86_64)
                    TARGET_ARCH="x86_64"
                    ;;
                *)
                    echo "Unsupported architecture: $2 (expected arm64 or x86_64)" >&2
                    exit 1
                    ;;
            esac
            shift 2
            ;;
        --version)
            VERSION="${2#v}"
            shift 2
            ;;
        --sign-identity)
            SIGN_IDENTITY="$2"
            shift 2
            ;;
        --zip)
            MAKE_ZIP=1
            shift
            ;;
        --dmg)
            MAKE_DMG=1
            shift
            ;;
        --output-dir)
            OUTPUT_DIR="$2"
            shift 2
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

EXECUTABLE_NAME="OpenFoxGo"
APP_DISPLAY_NAME="OpenFoxGo"
APP_BUNDLE_NAME="OpenFoxGo.app"
BUNDLE_ID="com.openfoxgo.macos"
MIN_MACOS="26.0"

BUILD_FLAGS=(-c release --package-path "$REPO_ROOT" --arch "$TARGET_ARCH")

echo "==> Building ${EXECUTABLE_NAME} (release, ${TARGET_ARCH}, macOS ${MIN_MACOS}+)..."
YEHUGOKIT_ARCH="$TARGET_ARCH" swift build "${BUILD_FLAGS[@]}"
BIN_DIR="$(YEHUGOKIT_ARCH="$TARGET_ARCH" swift build "${BUILD_FLAGS[@]}" --show-bin-path)"

BIN_PATH="$BIN_DIR/$EXECUTABLE_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: Built executable not found at $BIN_PATH" >&2
    exit 1
fi

APP_DIR="$OUTPUT_DIR/$APP_BUNDLE_NAME"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Assembling ${APP_BUNDLE_NAME} in ${OUTPUT_DIR}..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE_NAME"
chmod +x "$MACOS_DIR/$EXECUTABLE_NAME"

# Copy SwiftPM resource bundle(s) into .app/Contents/Resources/
while IFS= read -r -d '' bundle; do
    cp -R "$bundle" "$RESOURCES_DIR/"
done < <(find "$BIN_DIR" -maxdepth 1 -name "*.bundle" -print0)

# Compile Icon Composer AppIcon.icon into Assets.car when supported by local Xcode SDK.
# If the installed Xcode (e.g. Xcode 26.x on CI) rejects macOS 27-only keys like
# "features": ["refractivity"], fall back to a macOS 26-compatible copy so Assets.car
# is still compiled into the app bundle.
ICON_PROJECT="$REPO_ROOT/AppIcon.icon"
if [[ -d "$ICON_PROJECT" ]] && xcrun --find actool >/dev/null 2>&1; then
    ACTOOL_PLIST="$(mktemp "${TMPDIR:-/tmp}/actool-info.XXXXXX.plist")"
    ACTOOL_ERR="$(mktemp "${TMPDIR:-/tmp}/actool-err.XXXXXX.log")"
    if xcrun actool "$ICON_PROJECT" \
        --compile "$RESOURCES_DIR" \
        --app-icon AppIcon \
        --minimum-deployment-target "$MIN_MACOS" \
        --platform macosx \
        --output-partial-info-plist "$ACTOOL_PLIST" >/dev/null 2>"$ACTOOL_ERR"; then
        echo "==> Compiled AppIcon.icon into Assets.car"
    else
        echo "==> actool rejected native AppIcon.icon; retrying with macOS 26-compatible icon.json..."
        COMPAT_ICON_DIR="$(mktemp -d "${TMPDIR:-/tmp}/AppIcon-compat.XXXXXX")"
        COMPAT_ICON="$COMPAT_ICON_DIR/AppIcon.icon"
        cp -R "$ICON_PROJECT" "$COMPAT_ICON"
        python3 - "$COMPAT_ICON/icon.json" <<'PY'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1])
data = json.loads(p.read_text(encoding="utf-8"))
data.pop("features", None)
for group in data.get("groups", []):
    for key in (
        "refractivity",
        "refractivity-specializations",
        "specular-highlight-placement",
        "specular-highlight-placement-specializations",
    ):
        group.pop(key, None)
p.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
PY
        if xcrun actool "$COMPAT_ICON" \
            --compile "$RESOURCES_DIR" \
            --app-icon AppIcon \
            --minimum-deployment-target "$MIN_MACOS" \
            --platform macosx \
            --output-partial-info-plist "$ACTOOL_PLIST" >/dev/null 2>"$ACTOOL_ERR"; then
            echo "==> Compiled macOS 26-compatible AppIcon.icon into Assets.car"
        else
            echo "::warning::Failed to compile AppIcon.icon into Assets.car; falling back to AppIcon.icns." >&2
            cat "$ACTOOL_ERR" >&2 || true
        fi
        rm -rf "$COMPAT_ICON_DIR"
    fi
    rm -f "$ACTOOL_PLIST" "$ACTOOL_ERR"
fi

# Copy high-resolution Dock-aligned classic .icns fallback icon after actool
# (actool emits a smaller fallback AppIcon.icns alongside Assets.car).
ICNS_SRC="$REPO_ROOT/Sources/OpenFoxGo/Resources/AppIcon.icns"
if [[ -f "$ICNS_SRC" ]]; then
    cp "$ICNS_SRC" "$RESOURCES_DIR/AppIcon.icns"
fi

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_DISPLAY_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${EXECUTABLE_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_DISPLAY_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>OpenFoxGoGitHubRepository</key>
    <string>irisWirisW/OpenFoxGo</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.board-games</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_MACOS}</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>sgf</string>
            </array>
            <key>CFBundleTypeName</key>
            <string>Smart Game Format (SGF)</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
        </dict>
    </array>
</dict>
</plist>
EOF

echo -n "APPL????" > "$CONTENTS_DIR/PkgInfo"

if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "==> Ad-hoc signing ${APP_BUNDLE_NAME}..."
    codesign --force --deep --sign - "$APP_DIR"
else
    echo "==> Developer ID signing ${APP_BUNDLE_NAME} (Hardened Runtime)..."
    codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_DIR"
fi
codesign --verify --deep --strict "$APP_DIR"

if [[ ! -d "$RESOURCES_DIR/OpenFoxGo_OpenFoxGoDesktop.bundle" ]]; then
    echo "Error: Missing SwiftPM resource bundle in $RESOURCES_DIR" >&2
    exit 1
fi
if [[ ! -f "$RESOURCES_DIR/AppIcon.icns" ]]; then
    echo "Error: Missing AppIcon.icns in $RESOURCES_DIR" >&2
    exit 1
fi
if [[ ! -f "$RESOURCES_DIR/Assets.car" ]]; then
    echo "::warning::Assets.car was not generated in $RESOURCES_DIR (app will use AppIcon.icns fallback)." >&2
fi

ARTIFACT_STEM="OpenFoxGo-${VERSION}-macOS-${TARGET_ARCH}"

if [[ "$MAKE_ZIP" -eq 1 ]]; then
    ZIP_PATH="$OUTPUT_DIR/${ARTIFACT_STEM}.zip"
    echo "==> Creating ${ZIP_PATH}..."
    rm -f "$ZIP_PATH"
    ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"
fi

if [[ "$MAKE_DMG" -eq 1 ]]; then
    DMG_PATH="$OUTPUT_DIR/${ARTIFACT_STEM}.dmg"
    DMG_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/openfoxgo-dmg.XXXXXX")"
    echo "==> Creating ${DMG_PATH}..."
    rm -f "$DMG_PATH"
    cp -R "$APP_DIR" "$DMG_STAGE/"
    ln -s /Applications "$DMG_STAGE/Applications"
    hdiutil create \
        -volname "OpenFoxGo ${VERSION}" \
        -srcfolder "$DMG_STAGE" \
        -ov \
        -format UDZO \
        "$DMG_PATH" >/dev/null
    rm -rf "$DMG_STAGE"

    if [[ "$SIGN_IDENTITY" != "-" ]]; then
        codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
    fi
fi

if [[ "$MAKE_ZIP" -eq 1 || "$MAKE_DMG" -eq 1 ]]; then
    (
        cd "$OUTPUT_DIR"
        shasum -a 256 OpenFoxGo-* > SHA256SUMS.txt
    )
    echo "==> Generated SHA256SUMS.txt"
fi

echo "==> Packaging complete: $APP_DIR"
