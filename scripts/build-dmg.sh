#!/bin/bash
# build-dmg.sh — Build, sign, notarize, and package PDRHighlights as a DMG.
#
# Usage:
#   ./scripts/build-dmg.sh
#
# Prerequisites:
#   1. "Developer ID Application" certificate installed in keychain
#   2. Notarization credentials stored via:
#        xcrun notarytool store-credentials "PDRHighlights" \
#          --apple-id <your-apple-id> \
#          --team-id 7VZ44T4KBT \
#          --password <app-specific-password>

set -euo pipefail

# ── Configuration ─────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PROJECT="$PROJECT_DIR/PDRHighlights.xcodeproj"
SCHEME="PDRHighlights"
CONFIGURATION="Release"
EXPORT_OPTIONS="$SCRIPT_DIR/ExportOptions.plist"

BUILD_DIR="$PROJECT_DIR/build"
ARCHIVE_PATH="$BUILD_DIR/PDRHighlights.xcarchive"
EXPORT_DIR="$BUILD_DIR/export"
DMG_DIR="$BUILD_DIR/dmg"

APP_NAME="PDRHighlights"
SIGNING_IDENTITY="Developer ID Application"
NOTARY_PROFILE="PDRHighlights"

# Read version and build number from the project to name the DMG
BUILD_SETTINGS=$(xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" -showBuildSettings 2>/dev/null)
VERSION=$(echo "$BUILD_SETTINGS" | grep 'MARKETING_VERSION' | head -1 | awk '{print $NF}')
BUILD_NUM=$(echo "$BUILD_SETTINGS" | grep 'CURRENT_PROJECT_VERSION' | head -1 | awk '{print $NF}')
VERSION="${VERSION:-unknown}"
BUILD_NUM="${BUILD_NUM:-0}"
DMG_NAME="${APP_NAME}-${VERSION}.${BUILD_NUM}.dmg"
DMG_PATH="$BUILD_DIR/$DMG_NAME"

# ── Helpers ───────────────────────────────────────────────────────────
info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
error() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

# ── Prerequisite Checks ──────────────────────────────────────────────
info "Checking prerequisites..."

# Developer ID Application certificate
if ! security find-identity -v -p codesigning \
     | grep -q "Developer ID Application"; then
    error "No 'Developer ID Application' certificate found in keychain.
Install it from https://developer.apple.com/account/resources/certificates
or import a .p12 file with:
  security import DeveloperIDApplication.p12 -k ~/Library/Keychains/login.keychain-db"
fi
info "Developer ID Application certificate found."

# Notarization keychain profile
if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" \
     >/dev/null 2>&1; then
    error "Notarytool keychain profile '$NOTARY_PROFILE' not found.
Store credentials with:
  xcrun notarytool store-credentials \"$NOTARY_PROFILE\" \\
    --apple-id <your-apple-id> \\
    --team-id 7VZ44T4KBT \\
    --password <app-specific-password>"
fi
info "Notarytool keychain profile '$NOTARY_PROFILE' found."

# ExportOptions.plist
[[ -f "$EXPORT_OPTIONS" ]] \
  || error "ExportOptions.plist not found at $EXPORT_OPTIONS"

# ── Clean ─────────────────────────────────────────────────────────────
info "Cleaning build directory..."
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

# ── Archive ───────────────────────────────────────────────────────────
info "Archiving $SCHEME (Release)..."
xcodebuild archive \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -archivePath "$ARCHIVE_PATH" \
  -destination "generic/platform=macOS" \
  CODE_SIGN_IDENTITY="$SIGNING_IDENTITY" \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM=7VZ44T4KBT \
  | tail -3

[[ -d "$ARCHIVE_PATH" ]] \
  || error "Archive failed — $ARCHIVE_PATH not created."
info "Archive created."

# ── Export ────────────────────────────────────────────────────────────
info "Exporting archive with Developer ID signing..."
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_DIR" \
  -exportOptionsPlist "$EXPORT_OPTIONS" \
  | tail -3

APP_PATH="$EXPORT_DIR/$APP_NAME.app"
[[ -d "$APP_PATH" ]] \
  || error "Export failed — $APP_PATH not found."
info "Exported app."

# ── Create DMG ────────────────────────────────────────────────────────
info "Creating DMG..."
mkdir -p "$DMG_DIR"
cp -R "$APP_PATH" "$DMG_DIR/"
ln -s /Applications "$DMG_DIR/Applications"

# Create temporary read-write DMG, then convert to compressed read-only
TEMP_DMG="$BUILD_DIR/tmp.dmg"
hdiutil create \
  -volname "$APP_NAME" \
  -srcfolder "$DMG_DIR" \
  -ov \
  -format UDRW \
  "$TEMP_DMG"

hdiutil convert "$TEMP_DMG" \
  -format UDZO \
  -imagekey zlib-level=9 \
  -o "$DMG_PATH"

rm -f "$TEMP_DMG"
info "DMG created."

# ── Sign DMG ──────────────────────────────────────────────────────────
info "Signing DMG..."
codesign --force --sign "$SIGNING_IDENTITY" \
  --timestamp \
  "$DMG_PATH"
info "DMG signed."

# ── Notarize ──────────────────────────────────────────────────────────
info "Submitting DMG for notarization (this may take a few minutes)..."
xcrun notarytool submit "$DMG_PATH" \
  --keychain-profile "$NOTARY_PROFILE" \
  --wait

info "Notarization complete."

# ── Staple ────────────────────────────────────────────────────────────
info "Stapling notarization ticket..."
xcrun stapler staple "$DMG_PATH"
info "Ticket stapled."

# ── Verify ────────────────────────────────────────────────────────────
info "Verifying with spctl..."
spctl --assess --type open --context context:primary-signature \
  --verbose "$DMG_PATH"
info "Verification passed."

# ── Done ──────────────────────────────────────────────────────────────
echo ""
info "Build complete: $DMG_PATH"
