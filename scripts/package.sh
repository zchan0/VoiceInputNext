#!/usr/bin/env bash
set -euo pipefail

# VoiceInputNext macOS packaging & release script
# Zero external tool dependencies: uses swift, codesign, lipo, ditto, hdiutil, xcrun notarytool/stapler, spctl, shasum.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="VoiceInputNext"
INFO_PLIST="$ROOT_DIR/Info.plist"
RESOURCES_DIR="$ROOT_DIR/Resources"
ENTITLEMENTS="$ROOT_DIR/Packaging/VoiceInputNext.entitlements"

VERSION=""
BUILD_NUMBER="$(date +%Y%m%d.%H%M%S)"
ARCH="arm64"
SIGN_MODE="auto"
IDENTITY="${SIGN_IDENTITY:-}"
NOTARIZE=0
SKIP_TESTS=0
OUT_DIR="$ROOT_DIR/dist"

usage() {
    cat <<'EOF'
Usage: scripts/package.sh [options]

Options:
  --version <x.y.z>            CFBundleShortVersionString (default: read from Info.plist)
  --build <num>                CFBundleVersion (default: YYYYMMDD.HHMMSS)
  --arch <arm64|x86_64|universal>
                               Target architecture (default: arm64)
  --sign <auto|release|dev|adhoc>
                               Signing mode (default: auto)
                                 release: Developer ID Application + Hardened Runtime + Timestamp
                                 dev:     Apple Development + Entitlements
                                 adhoc:   Ad-hoc signing (`-`)
                                 auto:    Developer ID Application -> Apple Development -> ad-hoc
  --identity <name-or-hash>    Explicit codesign identity (or set SIGN_IDENTITY env var)
  --notarize                   Notarize & staple via xcrun notarytool (requires Developer ID)
                               Provide NOTARY_PROFILE keychain profile, OR
                               APPLE_ID + APPLE_TEAM_ID + APPLE_APP_PASSWORD env vars.
  --skip-tests                 Skip `swift test` before building
  --out <dir>                  Output directory (default: dist/)
  -h, --help                   Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version)     VERSION="$2"; shift 2 ;;
        --build)       BUILD_NUMBER="$2"; shift 2 ;;
        --arch)        ARCH="$2"; shift 2 ;;
        --sign)        SIGN_MODE="$2"; shift 2 ;;
        --identity)    IDENTITY="$2"; shift 2 ;;
        --notarize)    NOTARIZE=1; shift ;;
        --skip-tests)  SKIP_TESTS=1; shift ;;
        --out)         OUT_DIR="$2"; shift 2 ;;
        -h|--help)     usage; exit 0 ;;
        *)             echo "❌ Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if [[ -z "$VERSION" ]]; then
    VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$INFO_PLIST")"
fi

if [[ "$ARCH" != "arm64" && "$ARCH" != "x86_64" && "$ARCH" != "universal" ]]; then
    echo "❌ Unsupported --arch '$ARCH' (expected arm64, x86_64, or universal)" >&2
    exit 1
fi

if [[ "$SIGN_MODE" != "auto" && "$SIGN_MODE" != "release" && "$SIGN_MODE" != "dev" && "$SIGN_MODE" != "adhoc" ]]; then
    echo "❌ Unsupported --sign '$SIGN_MODE' (expected auto, release, dev, or adhoc)" >&2
    exit 1
fi

find_valid_identity() {
    local pattern="$1"
    security find-identity -v -p codesigning 2>/dev/null \
        | awk -v pat="$pattern" '$0 ~ pat && $0 !~ /CSSMERR_TP_CERT_REVOKED/ {print $2; exit}'
}

RESOLVED_SIGN_TYPE=""
RESOLVED_IDENTITY=""

resolve_signing() {
    if [[ -n "$IDENTITY" ]]; then
        RESOLVED_IDENTITY="$IDENTITY"
        if [[ "$SIGN_MODE" == "release" ]] || [[ "$IDENTITY" == *"Developer ID Application"* ]]; then
            RESOLVED_SIGN_TYPE="release"
        elif [[ "$IDENTITY" == "-" ]]; then
            RESOLVED_SIGN_TYPE="adhoc"
        else
            RESOLVED_SIGN_TYPE="dev"
        fi
        return
    fi

    case "$SIGN_MODE" in
        release)
            RESOLVED_IDENTITY="$(find_valid_identity 'Developer ID Application:')"
            if [[ -z "$RESOLVED_IDENTITY" ]]; then
                echo "❌ No valid 'Developer ID Application' certificate found in Keychain." >&2
                echo "   Install a Developer ID Application certificate or pass --identity / --sign dev / --sign adhoc." >&2
                exit 1
            fi
            RESOLVED_SIGN_TYPE="release"
            ;;
        dev)
            RESOLVED_IDENTITY="$(find_valid_identity 'Apple Development:')"
            if [[ -z "$RESOLVED_IDENTITY" ]]; then
                echo "❌ No valid 'Apple Development' certificate found in Keychain." >&2
                exit 1
            fi
            RESOLVED_SIGN_TYPE="dev"
            ;;
        adhoc)
            RESOLVED_IDENTITY="-"
            RESOLVED_SIGN_TYPE="adhoc"
            ;;
        auto)
            local dev_id
            dev_id="$(find_valid_identity 'Developer ID Application:')"
            if [[ -n "$dev_id" ]]; then
                RESOLVED_IDENTITY="$dev_id"
                RESOLVED_SIGN_TYPE="release"
            else
                local apple_dev
                apple_dev="$(find_valid_identity 'Apple Development:')"
                if [[ -n "$apple_dev" ]]; then
                    RESOLVED_IDENTITY="$apple_dev"
                    RESOLVED_SIGN_TYPE="dev"
                else
                    RESOLVED_IDENTITY="-"
                    RESOLVED_SIGN_TYPE="adhoc"
                fi
            fi
            ;;
    esac
}

submit_notary() {
    local artifact="$1"
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        xcrun notarytool submit "$artifact" --keychain-profile "$NOTARY_PROFILE" --wait
    elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" ]]; then
        xcrun notarytool submit "$artifact" \
            --apple-id "$APPLE_ID" \
            --team-id "$APPLE_TEAM_ID" \
            --password "$APPLE_APP_PASSWORD" \
            --wait
    else
        echo "❌ --notarize requires either NOTARY_PROFILE or APPLE_ID + APPLE_TEAM_ID + APPLE_APP_PASSWORD." >&2
        exit 1
    fi
}

resolve_signing

if [[ "$NOTARIZE" -eq 1 && "$RESOLVED_SIGN_TYPE" != "release" ]]; then
    echo "❌ --notarize requires a 'Developer ID Application' signature (resolved mode: $RESOLVED_SIGN_TYPE)." >&2
    exit 1
fi

echo "🚀 Packaging $APP_NAME v$VERSION (build $BUILD_NUMBER) | arch=$ARCH | sign=$RESOLVED_SIGN_TYPE"

cd "$ROOT_DIR"

if [[ "$SKIP_TESTS" -eq 0 ]]; then
    echo "🧪 Running unit tests..."
    swift test
fi

echo "🔨 Building release binary ($ARCH)..."
BINARY_PATH=""
if [[ "$ARCH" == "universal" ]]; then
    swift build -c release --arch arm64
    swift build -c release --arch x86_64
    ARM64_BIN="$(swift build -c release --arch arm64 --show-bin-path)/$APP_NAME"
    X86_BIN="$(swift build -c release --arch x86_64 --show-bin-path)/$APP_NAME"
    mkdir -p "$OUT_DIR"
    TMP_WORK="$(mktemp -d "${TMPDIR:-/tmp}/${APP_NAME}-pkg.XXXXXX")"
    trap 'rm -rf "$TMP_WORK"' EXIT
    BINARY_PATH="$TMP_WORK/$APP_NAME"
    lipo -create -output "$BINARY_PATH" "$ARM64_BIN" "$X86_BIN"
else
    swift build -c release --arch "$ARCH"
    BIN_DIR="$(swift build -c release --arch "$ARCH" --show-bin-path)"
    BINARY_PATH="$BIN_DIR/$APP_NAME"
    mkdir -p "$OUT_DIR"
    TMP_WORK="$(mktemp -d "${TMPDIR:-/tmp}/${APP_NAME}-pkg.XXXXXX")"
    trap 'rm -rf "$TMP_WORK"' EXIT
fi

APP_BUNDLE="$OUT_DIR/$APP_NAME.app"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BINARY_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$INFO_PLIST" "$APP_BUNDLE/Contents/Info.plist"

if [[ -d "$RESOURCES_DIR" ]]; then
    cp -R "$RESOURCES_DIR"/. "$APP_BUNDLE/Contents/Resources/"
fi

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP_BUNDLE/Contents/Info.plist"

if [[ -f "$APP_BUNDLE/Contents/Resources/AppIcon.icns" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile AppIcon" "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null \
        || /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP_BUNDLE/Contents/Info.plist"
fi

echo "🔏 Signing $APP_BUNDLE ($RESOLVED_SIGN_TYPE)..."
if [[ "$RESOLVED_SIGN_TYPE" == "release" ]]; then
    codesign --force --options runtime --timestamp \
        --entitlements "$ENTITLEMENTS" \
        --sign "$RESOLVED_IDENTITY" \
        "$APP_BUNDLE"
elif [[ "$RESOLVED_SIGN_TYPE" == "dev" ]]; then
    codesign --force \
        --entitlements "$ENTITLEMENTS" \
        --sign "$RESOLVED_IDENTITY" \
        "$APP_BUNDLE"
    SPCTL_OUT="$(spctl -a -vv "$APP_BUNDLE" 2>&1 || true)"
    if [[ "$SPCTL_OUT" == *"CSSMERR_TP_CERT_REVOKED"* ]]; then
        echo "⚠️  Apple Development certificate revoked; falling back to ad-hoc signing."
        codesign --force --sign - "$APP_BUNDLE"
        RESOLVED_SIGN_TYPE="adhoc"
    fi
else
    codesign --force --sign - "$APP_BUNDLE"
fi

codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

ZIP_NAME="${APP_NAME}-${VERSION}-${ARCH}.zip"
DMG_NAME="${APP_NAME}-${VERSION}-${ARCH}.dmg"
ZIP_PATH="$OUT_DIR/$ZIP_NAME"
DMG_PATH="$OUT_DIR/$DMG_NAME"
rm -f "$ZIP_PATH" "$DMG_PATH"

if [[ "$NOTARIZE" -eq 1 ]]; then
    echo "☁️  Submitting .app for Apple notarization..."
    NOTARY_ZIP="$TMP_WORK/${APP_NAME}-notary.zip"
    ditto -c -k --keepParent "$APP_BUNDLE" "$NOTARY_ZIP"
    submit_notary "$NOTARY_ZIP"
    echo "📎 Stapling notarization ticket to $APP_BUNDLE..."
    xcrun stapler staple "$APP_BUNDLE"
    xcrun stapler validate "$APP_BUNDLE"
fi

echo "📦 Creating ZIP archive: $ZIP_PATH"
ditto -c -k --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "💿 Creating DMG image: $DMG_PATH"
DMG_STAGE="$TMP_WORK/dmg-stage"
mkdir -p "$DMG_STAGE"
cp -R "$APP_BUNDLE" "$DMG_STAGE/$APP_NAME.app"
ln -s /Applications "$DMG_STAGE/Applications"
hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH" >/dev/null

if [[ "$NOTARIZE" -eq 1 ]]; then
    echo "☁️  Submitting DMG for Apple notarization..."
    submit_notary "$DMG_PATH"
    echo "📎 Stapling notarization ticket to $DMG_PATH..."
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
    echo "🛡️  Verifying Gatekeeper assessment..."
    spctl -a -vv --type open --context context:primary-signature "$DMG_PATH"
fi

echo "🔐 Generating SHA256SUMS.txt..."
(
    cd "$OUT_DIR"
    shasum -a 256 "$ZIP_NAME" "$DMG_NAME" > SHA256SUMS.txt
)

APP_SIZE="$(du -sh "$APP_BUNDLE" | awk '{print $1}')"
ZIP_SIZE="$(ls -lh "$ZIP_PATH" | awk '{print $5}')"
DMG_SIZE="$(ls -lh "$DMG_PATH" | awk '{print $5}')"

echo ""
echo "✅ Packaging complete!"
echo "   Version:   $VERSION ($BUILD_NUMBER)"
echo "   Arch:      $ARCH"
echo "   Signature: $RESOLVED_SIGN_TYPE (notarized=$NOTARIZE)"
echo "   App:       $APP_BUNDLE ($APP_SIZE)"
echo "   ZIP:       $ZIP_PATH ($ZIP_SIZE)"
echo "   DMG:       $DMG_PATH ($DMG_SIZE)"
echo "   Checksums: $OUT_DIR/SHA256SUMS.txt"
if [[ "$NOTARIZE" -eq 0 ]]; then
    echo ""
    echo "ℹ️  未公证构建提示：分发给其他 Mac 用户打开时如遇 Gatekeeper 提示，需在终端运行："
    echo "   xattr -cr /Applications/$APP_NAME.app"
fi
