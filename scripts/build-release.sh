#!/bin/bash
set -euo pipefail

# Clipbara Release Build & DMG Creation Script

# --- Signing configuration ---------------------------------------------------
# Default: ad-hoc signing (pre-Apple-Developer-Program fallback).
# For a notarized Developer ID release, run:
#   SIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" bash scripts/build-release.sh
# One-time setup for notarization credentials (after enrolling):
#   xcrun notarytool store-credentials "pasteclip-notary" \
#     --apple-id <apple-id-email> --team-id <TEAMID> --password <app-specific-password>
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-pasteclip-notary}"
# -----------------------------------------------------------------------------

APP_NAME="Clipbara"
SCHEME="Clipbara"
PROJECT="Clipbara.xcodeproj"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
BUILD_DIR="${PROJECT_DIR}/build"
ARCHIVE_PATH="${BUILD_DIR}/${APP_NAME}.xcarchive"
EXPORT_DIR="${BUILD_DIR}/export"
DMG_DIR="${BUILD_DIR}/dmg"
DMG_OUTPUT="${BUILD_DIR}/${APP_NAME}.dmg"
# Distribution entitlements: intentionally NO app sandbox.
# Shipped builds have always run unsandboxed (data lives in
# ~/Library/Application Support/com.minsang.PasteClip). Enabling the sandbox
# here would silently move user data into a container and "lose" history.
# The sandboxed variant is reserved for the future Mac App Store target.
DIST_ENTITLEMENTS="${PROJECT_DIR}/Clipbara/Clipbara-Distribution.entitlements"

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

if [ "${SIGN_IDENTITY}" != "-" ]; then
    echo "==> Release mode: Developer ID signing + notarization"
    echo "    Identity: ${SIGN_IDENTITY}"
    RUNTIME_FLAGS=(--options runtime --timestamp)
else
    echo "==> Release mode: ad-hoc signing (NOT notarized)"
    RUNTIME_FLAGS=()
fi

# Get version from Info.plist
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "${PROJECT_DIR}/Clipbara/Info.plist")
DMG_OUTPUT="${BUILD_DIR}/${APP_NAME}-${VERSION}.dmg"

echo "==> Building ${APP_NAME} v${VERSION} (Release)"

# Clean previous build
rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}" "${EXPORT_DIR}" "${DMG_DIR}"

# Generate Xcode project
echo "==> Generating Xcode project..."
cd "${PROJECT_DIR}"
xcodegen generate

# Archive
echo "==> Archiving..."
xcodebuild archive \
    -project "${PROJECT}" \
    -scheme "${SCHEME}" \
    -configuration Release \
    -archivePath "${ARCHIVE_PATH}" \
    CODE_SIGN_IDENTITY="-" \
    CODE_SIGNING_ALLOWED=YES \
    ONLY_ACTIVE_ARCH=NO \
    | tail -5

# Extract .app from archive
echo "==> Extracting app bundle..."
APP_PATH="${ARCHIVE_PATH}/Products/Applications/${APP_NAME}.app"
if [ ! -d "${APP_PATH}" ]; then
    # Fallback: try usr/local path
    APP_PATH="${ARCHIVE_PATH}/Products/usr/local/bin/${APP_NAME}.app"
fi

if [ ! -d "${APP_PATH}" ]; then
    echo "ERROR: Could not find ${APP_NAME}.app in archive"
    echo "Archive contents:"
    find "${ARCHIVE_PATH}/Products" -name "*.app" 2>/dev/null
    exit 1
fi

cp -R "${APP_PATH}" "${DMG_DIR}/"

echo "==> Re-signing app for distribution..."
if [ "${SIGN_IDENTITY}" != "-" ]; then
    # Developer ID: standard designated requirement (cert chain + identifier)
    # is stable across versions, so no custom DR needed. Explicit distribution
    # entitlements prevent the archive's dev entitlements from leaking in.
    codesign --force --sign "${SIGN_IDENTITY}" "${RUNTIME_FLAGS[@]}" \
        --entitlements "${DIST_ENTITLEMENTS}" \
        "${DMG_DIR}/${APP_NAME}.app"
else
    # Keep the ad-hoc designated requirement stable across local builds.
    BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "${DMG_DIR}/${APP_NAME}.app/Contents/Info.plist")
    codesign --force --sign - --requirements "=designated => identifier \"${BUNDLE_ID}\"" \
        --entitlements "${DIST_ENTITLEMENTS}" \
        "${DMG_DIR}/${APP_NAME}.app"
fi

# Create symlink to /Applications in DMG staging
ln -s /Applications "${DMG_DIR}/Applications"

# Create DMG
echo "==> Creating DMG..."
hdiutil create \
    -volname "${APP_NAME}" \
    -srcfolder "${DMG_DIR}" \
    -ov \
    -format UDZO \
    "${DMG_OUTPUT}"

# Stapling changes the DMG bytes, so calculate the checksum afterwards.
if [ "${SIGN_IDENTITY}" != "-" ]; then
    echo "==> Signing DMG with Developer ID..."
    codesign --force --sign "${SIGN_IDENTITY}" --timestamp "${DMG_OUTPUT}"

    echo "==> Submitting to Apple notary service (this can take a few minutes)..."
    if ! xcrun notarytool submit "${DMG_OUTPUT}" --keychain-profile "${NOTARY_PROFILE}" --wait; then
        echo "    FATAL: notarization failed or was rejected."
        echo "    Inspect with: xcrun notarytool log <submission-id> --keychain-profile ${NOTARY_PROFILE}"
        exit 1
    fi

    echo "==> Stapling notarization ticket..."
    xcrun stapler staple "${DMG_OUTPUT}"

    echo "==> Gatekeeper assessment..."
    if ! spctl --assess --type open --context context:primary-signature -v "${DMG_OUTPUT}"; then
        echo "    FATAL: Gatekeeper rejected the stapled DMG"
        exit 1
    fi
    echo "    OK: notarized and stapled"
fi

# Verify code signing inside DMG
echo "==> Verifying code signing inside DMG..."
VERIFY_MOUNT="${BUILD_DIR}/verify_mount"
mkdir -p "${VERIFY_MOUNT}"
hdiutil attach "${DMG_OUTPUT}" -nobrowse -mountpoint "${VERIFY_MOUNT}" -quiet

VERIFY_OUTPUT=$(codesign -d -v "${VERIFY_MOUNT}/${APP_NAME}.app" 2>&1)
VERIFY_ID=$(echo "${VERIFY_OUTPUT}" | grep "^Identifier=" | head -1 | sed 's/^Identifier=//')
VERIFY_FLAGS=$(echo "${VERIFY_OUTPUT}" | grep "^CodeDirectory" || true)

# Check 1: Must have proper bundle identifier (not just binary name)
if [ "${VERIFY_ID}" != "com.minsang.PasteClip" ]; then
    echo "    FATAL: DMG app has wrong identifier: '${VERIFY_ID}' (expected 'com.minsang.PasteClip')"
    hdiutil detach "${VERIFY_MOUNT}" -quiet
    exit 1
fi

# Check 2: Must not be linker-signed (which means re-sign didn't apply)
if echo "${VERIFY_FLAGS}" | grep -q "linker-signed"; then
    echo "    FATAL: DMG app is only linker-signed (re-sign was not applied)"
    hdiutil detach "${VERIFY_MOUNT}" -quiet
    exit 1
fi

# Check 2b: Developer ID builds must carry the Developer ID authority
if [ "${SIGN_IDENTITY}" != "-" ]; then
    AUTH_OUTPUT=$(codesign -d -vv "${VERIFY_MOUNT}/${APP_NAME}.app" 2>&1)
    if ! echo "${AUTH_OUTPUT}" | grep -q "Authority=Developer ID Application"; then
        echo "    FATAL: app inside DMG is not signed with a Developer ID certificate"
        hdiutil detach "${VERIFY_MOUNT}" -quiet
        exit 1
    fi
fi

# Check 3: Deep verification
DEEP_OUTPUT=$(codesign -vvv --deep "${VERIFY_MOUNT}/${APP_NAME}.app" 2>&1)
if ! echo "${DEEP_OUTPUT}" | grep -q "valid on disk"; then
    echo "    FATAL: DMG app failed deep code signing verification"
    echo "    ${DEEP_OUTPUT}"
    hdiutil detach "${VERIFY_MOUNT}" -quiet
    exit 1
fi

hdiutil detach "${VERIFY_MOUNT}" -quiet
echo "    ✓ Code signing verified (id=${VERIFY_ID}, deep validation passed)"

# Calculate SHA256
SHA256=$(shasum -a 256 "${DMG_OUTPUT}" | awk '{print $1}')

echo ""
echo "==> Build complete!"
echo "    DMG: ${DMG_OUTPUT}"
echo "    SHA256: ${SHA256}"
echo "    Size: $(du -h "${DMG_OUTPUT}" | awk '{print $1}')"

echo ""
echo "==> To create a GitHub release:"
echo "    git tag v${VERSION}"
echo "    git push origin v${VERSION}"
echo "    gh release create v${VERSION} \"${DMG_OUTPUT}\" --title \"Clipbara v${VERSION}\" --notes \"Release v${VERSION}\""
