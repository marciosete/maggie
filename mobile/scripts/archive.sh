#!/usr/bin/env bash
#
# Archives Maggie Mobile for iPhone and iPad and, with App Store Connect API credentials,
# uploads it to TestFlight.
#
#   1. builds libghostty-vt as an xcframework
#   2. archives the MaggieMobile scheme for generic/platform=iOS
#   3. with APPLE_API_KEY_ID, APPLE_API_ISSUER_ID and APPLE_API_KEY_PATH set (an App
#      Store Connect API key, .p8), exports for App Store Connect and uploads it.
#      Without them it stops after the archive and prints where it is.
#
# Usage: mobile/scripts/archive.sh [--unsigned]
#
#   --unsigned   archive without signing, to check the app builds for a device. Such an
#                archive can't be installed or uploaded.
#
# Signing uses Xcode's automatic signing with DEVELOPMENT_TEAM (your team ID) set in the
# environment. See mobile/SETUP.md for the account, the push key
# and TestFlight.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT/MaggieMobile/MaggieMobile.xcodeproj"
OUT="${OUT:-$ROOT/MaggieMobile/build/archive}"
ARCHIVE="$OUT/MaggieMobile.xcarchive"
UNSIGNED=0

for arg in "$@"; do
    case "$arg" in
        --unsigned) UNSIGNED=1 ;;
        *)
            echo "usage: mobile/scripts/archive.sh [--unsigned]" >&2
            exit 2
            ;;
    esac
done

echo "==> Building libghostty-vt.xcframework"
# Optimized, as the app is. Zig 0.17.0's debug std doesn't compile for iOS either.
# The version is given because Zig otherwise reads it from git, and refuses a commit
# that carries one of Maggie's release tags.
VERSION="$(sed -n 's/^ *\.version = "\(.*\)",$/\1/p' "$ROOT/../build.zig.zon")"
(cd "$ROOT/.." && zig build -Demit-lib-vt -Demit-xcframework -Doptimize=ReleaseFast -Dversion-string="$VERSION")

mkdir -p "$OUT"
rm -rf "$ARCHIVE"

SIGNING=()
if [ "$UNSIGNED" = 1 ]; then
    SIGNING=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="")
elif [ -n "${DEVELOPMENT_TEAM:-}" ]; then
    SIGNING=(DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" -allowProvisioningUpdates)
    # With an API key, Xcode needs no signed-in account to make the certificate and
    # profile.
    if [ -n "${APPLE_API_KEY_ID:-}" ] && [ -n "${APPLE_API_ISSUER_ID:-}" ] && [ -n "${APPLE_API_KEY_PATH:-}" ]; then
        SIGNING+=(
            -authenticationKeyID "$APPLE_API_KEY_ID"
            -authenticationKeyIssuerID "$APPLE_API_ISSUER_ID"
            -authenticationKeyPath "$APPLE_API_KEY_PATH"
        )
    fi
else
    echo "error: set DEVELOPMENT_TEAM to your Apple team ID to sign, or pass --unsigned." >&2
    exit 1
fi

echo "==> Archiving MaggieMobile"
xcodebuild archive \
    -project "$PROJECT" \
    -scheme MaggieMobile \
    -configuration Release \
    -destination "generic/platform=iOS" \
    -archivePath "$ARCHIVE" \
    "${SIGNING[@]}"

if [ "$UNSIGNED" = 1 ] || [ -z "${APPLE_API_KEY_ID:-}" ] || [ -z "${APPLE_API_ISSUER_ID:-}" ] || [ -z "${APPLE_API_KEY_PATH:-}" ]; then
    echo "==> Archived: $ARCHIVE"
    if [ "$UNSIGNED" = 0 ]; then
        echo "    Set APPLE_API_KEY_ID, APPLE_API_ISSUER_ID and APPLE_API_KEY_PATH to upload to TestFlight,"
        echo "    or open it in Xcode's Organizer and choose Distribute App."
    fi
    exit 0
fi

EXPORT_OPTIONS="$OUT/ExportOptions.plist"
cat > "$EXPORT_OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>app-store-connect</string>
    <key>destination</key>
    <string>upload</string>
    <key>teamID</key>
    <string>${DEVELOPMENT_TEAM}</string>
    <key>signingStyle</key>
    <string>automatic</string>
    <key>uploadSymbols</key>
    <true/>
</dict>
</plist>
PLIST

echo "==> Uploading to App Store Connect (TestFlight)"
xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" \
    -exportOptionsPlist "$EXPORT_OPTIONS" \
    -exportPath "$OUT/export" \
    -allowProvisioningUpdates \
    -authenticationKeyID "$APPLE_API_KEY_ID" \
    -authenticationKeyIssuerID "$APPLE_API_ISSUER_ID" \
    -authenticationKeyPath "$APPLE_API_KEY_PATH"

echo "==> Uploaded. It shows in TestFlight once App Store Connect has processed it."
