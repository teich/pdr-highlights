#!/bin/bash
# build-dmg.sh — Build, sign, notarize, and package PDRHighlights as a DMG.
#
# Usage:
#   ./scripts/build-dmg.sh
#   ./scripts/build-dmg.sh --publish
#   ./scripts/build-dmg.sh --publish --env-file ./.env.release
#
# Prerequisites:
#   1. "Developer ID Application" certificate installed in keychain
#   2. Notarization credentials stored via:
#        xcrun notarytool store-credentials "PDRHighlights" \
#          --apple-id <your-apple-id> \
#          --team-id 7VZ44T4KBT \
#          --password <app-specific-password>
#   3. For --publish mode, Wrangler authenticated for R2 uploads
#      (global `wrangler` or `npx wrangler`)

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

PUBLISH=false
ENV_FILE="$PROJECT_DIR/.env"
R2_PREFIX_DEFAULT="releases"
WRANGLER_CMD=()

usage() {
  cat <<USAGE
Usage:
  ./scripts/build-dmg.sh [--publish] [--env-file <path>]

Options:
  --publish          Upload DMG and checksum files to Cloudflare R2.
  --env-file <path>  Environment file for publish settings (default: ./.env).
  -h, --help         Show this help.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --publish)
      PUBLISH=true
      ;;
    --env-file)
      shift
      [[ $# -gt 0 ]] || {
        echo "Missing value for --env-file" >&2
        usage
        exit 1
      }
      ENV_FILE="$1"
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage
      exit 1
      ;;
  esac
  shift
done

# Read build identifiers from the project for naming/versioned upload keys.
BUILD_SETTINGS=$(xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" -showBuildSettings 2>/dev/null)
VERSION=$(echo "$BUILD_SETTINGS" | grep 'MARKETING_VERSION' | head -1 | awk '{print $NF}')
VERSION="${VERSION:-unknown}"
BUILD_NUMBER=$(echo "$BUILD_SETTINGS" | grep 'CURRENT_PROJECT_VERSION' | head -1 | awk '{print $NF}')
BUILD_NUMBER="${BUILD_NUMBER:-}"

if [[ -n "$BUILD_NUMBER" ]]; then
  RELEASE_TAG="${VERSION}-${BUILD_NUMBER}"
else
  RELEASE_TAG="$VERSION"
fi

DMG_NAME="${APP_NAME}-${VERSION}.dmg"
DMG_PATH="$BUILD_DIR/$DMG_NAME"

# ── Helpers ───────────────────────────────────────────────────────────
info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
error() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

publish_to_r2() {
  local checksum versioned_object latest_object versioned_sha_object latest_sha_object
  local versioned_sha_path latest_sha_path

  checksum=$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')

  versioned_object="$R2_PREFIX/${APP_NAME}-${RELEASE_TAG}.dmg"
  latest_object="$R2_PREFIX/${APP_NAME}-latest.dmg"
  versioned_sha_object="$R2_PREFIX/${APP_NAME}-${RELEASE_TAG}.sha256"
  latest_sha_object="$R2_PREFIX/${APP_NAME}-latest.sha256"

  versioned_sha_path="$BUILD_DIR/${APP_NAME}-${RELEASE_TAG}.sha256"
  latest_sha_path="$BUILD_DIR/${APP_NAME}-latest.sha256"

  printf '%s  %s\n' "$checksum" "$(basename "$versioned_object")" > "$versioned_sha_path"
  printf '%s  %s\n' "$checksum" "$(basename "$latest_object")" > "$latest_sha_path"

  info "Uploading versioned DMG to R2: $versioned_object"
  "${WRANGLER_CMD[@]}" r2 object put "$R2_BUCKET/$versioned_object" --file "$DMG_PATH"

  info "Updating latest DMG alias in R2: $latest_object"
  "${WRANGLER_CMD[@]}" r2 object put "$R2_BUCKET/$latest_object" --file "$DMG_PATH"

  info "Uploading checksum files to R2"
  "${WRANGLER_CMD[@]}" r2 object put "$R2_BUCKET/$versioned_sha_object" --file "$versioned_sha_path" --content-type "text/plain; charset=utf-8"
  "${WRANGLER_CMD[@]}" r2 object put "$R2_BUCKET/$latest_sha_object" --file "$latest_sha_path" --content-type "text/plain; charset=utf-8"

  echo ""
  info "R2 upload complete."
  info "R2 objects:"
  echo "  - $R2_BUCKET/$versioned_object"
  echo "  - $R2_BUCKET/$latest_object"
  echo "  - $R2_BUCKET/$versioned_sha_object"
  echo "  - $R2_BUCKET/$latest_sha_object"

  if [[ -n "${R2_PUBLIC_BASE_URL:-}" ]]; then
    local base
    base="${R2_PUBLIC_BASE_URL%/}"
    echo ""
    info "Public URLs:"
    echo "  - Versioned DMG: ${base}/${versioned_object}"
    echo "  - Latest DMG:    ${base}/${latest_object}"
    echo "  - Latest SHA256: ${base}/${latest_sha_object}"
  fi
}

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

if [[ "$PUBLISH" == "true" ]]; then
  [[ -f "$ENV_FILE" ]] || error "Publish mode requested, but env file not found: $ENV_FILE"

  # shellcheck disable=SC1090
  set -a
  source "$ENV_FILE"
  set +a

  if command -v wrangler >/dev/null 2>&1; then
    WRANGLER_CMD=(wrangler)
  elif command -v npx >/dev/null 2>&1; then
    WRANGLER_CMD=(npx --yes wrangler)
  else
    error "Wrangler is required for --publish. Install wrangler globally or install Node.js so npx can run wrangler."
  fi

  [[ -n "${R2_BUCKET:-}" ]] \
    || error "R2_BUCKET is required in $ENV_FILE for --publish"

  R2_PREFIX="${R2_PREFIX:-$R2_PREFIX_DEFAULT}"
  R2_PREFIX="${R2_PREFIX#/}"
  R2_PREFIX="${R2_PREFIX%/}"
  [[ -n "$R2_PREFIX" ]] \
    || error "R2_PREFIX resolved to empty. Set R2_PREFIX in $ENV_FILE or remove it to use default '$R2_PREFIX_DEFAULT'."

  info "Publish mode enabled (bucket: $R2_BUCKET, prefix: $R2_PREFIX)."
  info "Using Wrangler command: ${WRANGLER_CMD[*]}"
fi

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

if [[ "$PUBLISH" == "true" ]]; then
  publish_to_r2
fi

# ── Done ──────────────────────────────────────────────────────────────
echo ""
info "Build complete: $DMG_PATH"
if [[ "$PUBLISH" == "true" ]]; then
  info "Published release tag: $RELEASE_TAG"
fi
