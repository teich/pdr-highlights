#!/bin/bash
# build-dmg.sh — Build, sign, notarize, and package PDRHighlights as a DMG.
#
# Usage:
#   ./scripts/build-dmg.sh
#   ./scripts/build-dmg.sh --build-only
#   ./scripts/build-dmg.sh --publish
#   ./scripts/build-dmg.sh --upload [--dmg-path ./build/PDRHighlights-1.2.3.dmg]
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
UPLOAD_ONLY=false
BUILD_ONLY=false
RELEASE_MODE=""
UPLOAD_DMG_PATH=""
ENV_FILE="$PROJECT_DIR/.env"
R2_PREFIX_DEFAULT="releases"
WRANGLER_CMD=()
WRANGLER_R2_FLAGS=(--remote)
VERIFY_MAX_ATTEMPTS_DEFAULT=8
VERIFY_RETRY_SECONDS_DEFAULT=2
VERIFY_MAX_ATTEMPTS="$VERIFY_MAX_ATTEMPTS_DEFAULT"
VERIFY_RETRY_SECONDS="$VERIFY_RETRY_SECONDS_DEFAULT"

usage() {
  cat <<USAGE
Usage:
  ./scripts/build-dmg.sh [--publish] [--build-only] [--env-file <path>]
  ./scripts/build-dmg.sh --upload [--dmg-path <path>] [--env-file <path>]

Options:
  --publish          Full release mode: build/sign/notarize, then upload to R2.
                    (Default behavior.)
  --build-only       Build/sign/notarize only. Skip all uploads.
  --upload           Upload an existing DMG to Cloudflare R2 only.
                    Skips build/sign/notarize.
  --dmg-path <path>  DMG path for --upload mode.
                    Defaults to ./build/PDRHighlights-<version>.dmg.
  --env-file <path>  Environment file for publish settings (default: ./.env).
  -h, --help         Show this help.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --publish)
      if [[ -n "$RELEASE_MODE" && "$RELEASE_MODE" != "publish" ]]; then
        echo "--publish cannot be combined with --$RELEASE_MODE." >&2
        usage
        exit 1
      fi
      RELEASE_MODE="publish"
      ;;
    --build-only)
      if [[ -n "$RELEASE_MODE" && "$RELEASE_MODE" != "build-only" ]]; then
        echo "--build-only cannot be combined with --$RELEASE_MODE." >&2
        usage
        exit 1
      fi
      RELEASE_MODE="build-only"
      ;;
    --upload)
      if [[ -n "$RELEASE_MODE" && "$RELEASE_MODE" != "upload" ]]; then
        echo "--upload cannot be combined with --$RELEASE_MODE." >&2
        usage
        exit 1
      fi
      RELEASE_MODE="upload"
      ;;
    --dmg-path)
      shift
      [[ $# -gt 0 ]] || {
        echo "Missing value for --dmg-path" >&2
        usage
        exit 1
      }
      UPLOAD_DMG_PATH="$1"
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

case "$RELEASE_MODE" in
  "")
    # Default mode: full build/notarize + upload
    PUBLISH=true
    ;;
  publish)
    PUBLISH=true
    ;;
  build-only)
    BUILD_ONLY=true
    ;;
  upload)
    UPLOAD_ONLY=true
    PUBLISH=true
    ;;
esac

if [[ -n "$UPLOAD_DMG_PATH" && "$UPLOAD_ONLY" != "true" ]]; then
  echo "--dmg-path can only be used with --upload." >&2
  usage
  exit 1
fi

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
if [[ -n "$UPLOAD_DMG_PATH" ]]; then
  DMG_PATH="$UPLOAD_DMG_PATH"
fi

VERSIONED_OBJECT_DMG_NAME="${APP_NAME}-${RELEASE_TAG}.dmg"
VERSIONED_OBJECT_SHA_NAME="${APP_NAME}-${RELEASE_TAG}.sha256"
LATEST_OBJECT_DMG_NAME="${APP_NAME}-latest.dmg"
LATEST_OBJECT_SHA_NAME="${APP_NAME}-latest.sha256"

if [[ "$UPLOAD_ONLY" == "true" ]]; then
  VERSIONED_OBJECT_DMG_NAME="$(basename "$DMG_PATH")"
  if [[ "$VERSIONED_OBJECT_DMG_NAME" == *.dmg ]]; then
    VERSIONED_OBJECT_SHA_NAME="${VERSIONED_OBJECT_DMG_NAME%.dmg}.sha256"
    RELEASE_TAG="${VERSIONED_OBJECT_DMG_NAME%.dmg}"
  else
    VERSIONED_OBJECT_SHA_NAME="${VERSIONED_OBJECT_DMG_NAME}.sha256"
    RELEASE_TAG="$VERSIONED_OBJECT_DMG_NAME"
  fi
fi

# ── Helpers ───────────────────────────────────────────────────────────
info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
error() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

publish_to_r2() {
  local checksum versioned_object latest_object versioned_sha_object latest_sha_object
  local versioned_sha_path latest_sha_path

  mkdir -p "$BUILD_DIR"

  checksum=$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')

  versioned_object="$R2_PREFIX/$VERSIONED_OBJECT_DMG_NAME"
  latest_object="$R2_PREFIX/$LATEST_OBJECT_DMG_NAME"
  versioned_sha_object="$R2_PREFIX/$VERSIONED_OBJECT_SHA_NAME"
  latest_sha_object="$R2_PREFIX/$LATEST_OBJECT_SHA_NAME"

  versioned_sha_path="$BUILD_DIR/$VERSIONED_OBJECT_SHA_NAME"
  latest_sha_path="$BUILD_DIR/$LATEST_OBJECT_SHA_NAME"

  printf '%s  %s\n' "$checksum" "$(basename "$versioned_object")" > "$versioned_sha_path"
  printf '%s  %s\n' "$checksum" "$(basename "$latest_object")" > "$latest_sha_path"

  info "Uploading versioned DMG to R2: $versioned_object"
  "${WRANGLER_CMD[@]}" r2 object put "${WRANGLER_R2_FLAGS[@]}" "$R2_BUCKET/$versioned_object" --file "$DMG_PATH"

  info "Uploading versioned checksum file to R2: $versioned_sha_object"
  "${WRANGLER_CMD[@]}" r2 object put "${WRANGLER_R2_FLAGS[@]}" "$R2_BUCKET/$versioned_sha_object" --file "$versioned_sha_path" --content-type "text/plain; charset=utf-8"

  info "Updating latest DMG alias in R2: $latest_object"
  "${WRANGLER_CMD[@]}" r2 object put "${WRANGLER_R2_FLAGS[@]}" "$R2_BUCKET/$latest_object" --file "$DMG_PATH"

  info "Uploading latest checksum file to R2: $latest_sha_object"
  "${WRANGLER_CMD[@]}" r2 object put "${WRANGLER_R2_FLAGS[@]}" "$R2_BUCKET/$latest_sha_object" --file "$latest_sha_path" --content-type "text/plain; charset=utf-8"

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

verify_r2_object() {
  local object_key="$1"
  local expected_sha="${2:-}"
  local tmp_path remote_sha reason attempt
  attempt=1

  while true; do
    tmp_path="$(mktemp "$BUILD_DIR/r2-verify.XXXXXX")"

    if ! "${WRANGLER_CMD[@]}" r2 object get "${WRANGLER_R2_FLAGS[@]}" "$R2_BUCKET/$object_key" --file "$tmp_path" >/dev/null 2>&1; then
      reason="could not read back object from R2"
    else
      if [[ -n "$expected_sha" ]]; then
        remote_sha=$(shasum -a 256 "$tmp_path" | awk '{print $1}')
        if [[ "$remote_sha" != "$expected_sha" ]]; then
          reason="checksum mismatch (expected $expected_sha, got $remote_sha)"
        else
          rm -f "$tmp_path"
          info "Verified in R2: $R2_BUCKET/$object_key"
          return 0
        fi
      else
        rm -f "$tmp_path"
        info "Verified in R2: $R2_BUCKET/$object_key"
        return 0
      fi
    fi

    rm -f "$tmp_path"

    if (( attempt >= VERIFY_MAX_ATTEMPTS )); then
      error "Upload verification failed for '$R2_BUCKET/$object_key' after $VERIFY_MAX_ATTEMPTS attempts: $reason."
    fi

    info "Verification retry $attempt/$VERIFY_MAX_ATTEMPTS for '$R2_BUCKET/$object_key' in ${VERIFY_RETRY_SECONDS}s ($reason)."
    attempt=$((attempt + 1))
    sleep "$VERIFY_RETRY_SECONDS"
  done
}

verify_r2_checksum_file() {
  local object_key="$1"
  local expected_content="$2"
  local tmp_path got reason attempt
  attempt=1

  while true; do
    tmp_path="$(mktemp "$BUILD_DIR/r2-verify-checksum.XXXXXX")"

    if ! "${WRANGLER_CMD[@]}" r2 object get "${WRANGLER_R2_FLAGS[@]}" "$R2_BUCKET/$object_key" --file "$tmp_path" >/dev/null 2>&1; then
      reason="could not read back checksum file from R2"
    else
      if grep -Fxq "$expected_content" "$tmp_path"; then
        rm -f "$tmp_path"
        info "Verified checksum file in R2: $R2_BUCKET/$object_key"
        return 0
      fi
      got="$(cat "$tmp_path" 2>/dev/null || true)"
      reason="checksum file content mismatch (got '$got')"
    fi

    rm -f "$tmp_path"

    if (( attempt >= VERIFY_MAX_ATTEMPTS )); then
      error "Upload verification failed for checksum file '$R2_BUCKET/$object_key' after $VERIFY_MAX_ATTEMPTS attempts: $reason."
    fi

    info "Verification retry $attempt/$VERIFY_MAX_ATTEMPTS for checksum file '$R2_BUCKET/$object_key' in ${VERIFY_RETRY_SECONDS}s ($reason)."
    attempt=$((attempt + 1))
    sleep "$VERIFY_RETRY_SECONDS"
  done
}

# ── Prerequisite Checks ──────────────────────────────────────────────
info "Checking prerequisites..."

if [[ "$UPLOAD_ONLY" != "true" ]]; then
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
else
  [[ -f "$DMG_PATH" ]] || error "Upload mode requested, but DMG not found: $DMG_PATH"
  info "Upload-only mode: skipping signing/notarization checks."
fi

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

  VERIFY_MAX_ATTEMPTS="${VERIFY_MAX_ATTEMPTS:-$VERIFY_MAX_ATTEMPTS_DEFAULT}"
  VERIFY_RETRY_SECONDS="${VERIFY_RETRY_SECONDS:-$VERIFY_RETRY_SECONDS_DEFAULT}"
  [[ "$VERIFY_MAX_ATTEMPTS" =~ ^[0-9]+$ && "$VERIFY_MAX_ATTEMPTS" -ge 1 ]] \
    || error "VERIFY_MAX_ATTEMPTS must be a positive integer (got '$VERIFY_MAX_ATTEMPTS')."
  [[ "$VERIFY_RETRY_SECONDS" =~ ^[0-9]+$ && "$VERIFY_RETRY_SECONDS" -ge 1 ]] \
    || error "VERIFY_RETRY_SECONDS must be a positive integer (got '$VERIFY_RETRY_SECONDS')."

  info "Publish mode enabled (bucket: $R2_BUCKET, prefix: $R2_PREFIX)."
  info "Using Wrangler command: ${WRANGLER_CMD[*]}"
  info "Using Wrangler R2 flags: ${WRANGLER_R2_FLAGS[*]}"
  info "Verification retries: attempts=$VERIFY_MAX_ATTEMPTS delay=${VERIFY_RETRY_SECONDS}s"
  if [[ -n "${CLOUDFLARE_ACCOUNT_ID:-}" ]]; then
    info "Using Cloudflare account ID from environment: $CLOUDFLARE_ACCOUNT_ID"
  else
    info "CLOUDFLARE_ACCOUNT_ID not set; Wrangler will use its default account context."
  fi
fi

if [[ "$UPLOAD_ONLY" != "true" ]]; then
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
else
  info "Using existing DMG for upload: $DMG_PATH"
fi

if [[ "$PUBLISH" == "true" ]]; then
  publish_to_r2

  checksum="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
  versioned_object="$R2_PREFIX/$VERSIONED_OBJECT_DMG_NAME"
  versioned_sha_object="$R2_PREFIX/$VERSIONED_OBJECT_SHA_NAME"

  verify_r2_object "$versioned_object" "$checksum"
  verify_r2_checksum_file "$versioned_sha_object" "$checksum  $VERSIONED_OBJECT_DMG_NAME"
  info "Skipping strict verification for latest aliases (eventual consistency expected)."
fi

# ── Done ──────────────────────────────────────────────────────────────
echo ""
info "Build complete: $DMG_PATH"
if [[ "$PUBLISH" == "true" ]]; then
  info "Published release tag: $RELEASE_TAG"
fi
