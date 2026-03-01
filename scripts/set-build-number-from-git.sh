#!/bin/bash

set -euo pipefail

if [[ -z "${TARGET_BUILD_DIR:-}" || -z "${INFOPLIST_PATH:-}" ]]; then
  echo "warning: Missing TARGET_BUILD_DIR or INFOPLIST_PATH; skipping git build number."
  exit 0
fi

PLIST_PATH="${TARGET_BUILD_DIR}/${INFOPLIST_PATH}"
if [[ ! -f "$PLIST_PATH" ]]; then
  echo "warning: Built Info.plist not found at '${PLIST_PATH}'; skipping git build number."
  exit 0
fi

if ! GIT_ROOT=$(/usr/bin/git -C "${SRCROOT:-.}" rev-parse --show-toplevel 2>/dev/null); then
  echo "warning: Git repository not found; keeping existing CFBundleVersion."
  exit 0
fi

BUILD_NUMBER=$(/usr/bin/git -C "$GIT_ROOT" rev-list --count HEAD)
if [[ -z "$BUILD_NUMBER" ]]; then
  echo "warning: Unable to compute git commit count; keeping existing CFBundleVersion."
  exit 0
fi

if /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$PLIST_PATH" >/dev/null 2>&1; then
  :
else
  /usr/libexec/PlistBuddy -c "Add :CFBundleVersion string $BUILD_NUMBER" "$PLIST_PATH" >/dev/null
fi

echo "Set CFBundleVersion to git commit count: ${BUILD_NUMBER}"
