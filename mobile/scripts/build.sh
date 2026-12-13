#!/usr/bin/env bash
#
# Builds Maggie Mobile, the iPhone and iPad companion, for the iOS Simulator:
#
#   1. libghostty-vt as an xcframework (zig build -Demit-lib-vt -Demit-xcframework),
#      which the app renders terminals with
#   2. the app with xcodebuild, and with `test`, its unit tests
#
# Usage: mobile/scripts/build.sh [build | test] [destination...]
#
#   build (default)   build the app for each destination
#   test              build and run the unit tests on each destination
#
# Destinations default to an iPad and an iPhone simulator. Pass xcodebuild
# destinations to choose, e.g. 'platform=iOS Simulator,name=iPhone 17'.
#
# Simulator builds need no signing. For a device or TestFlight, see
# mobile/scripts/archive.sh.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ACTION="${1:-build}"
shift || true

DESTINATIONS=("$@")
if [ ${#DESTINATIONS[@]} -eq 0 ]; then
    DESTINATIONS=(
        "platform=iOS Simulator,name=iPad Pro 13-inch (M5)"
        "platform=iOS Simulator,name=iPhone 17"
    )
fi

case "$ACTION" in
    build | test) ;;
    *)
        echo "usage: mobile/scripts/build.sh [build | test] [destination...]" >&2
        exit 2
        ;;
esac

echo "==> Building libghostty-vt.xcframework"
# Optimized because Zig 0.17.0's debug std doesn't compile for iOS.
# The version is given because Zig otherwise reads it from git, and refuses a commit
# that carries one of Maggie's release tags.
VERSION="$(sed -n 's/^ *\.version = "\(.*\)",$/\1/p' "$ROOT/../build.zig.zon")"
(cd "$ROOT/.." && zig build -Demit-lib-vt -Demit-xcframework -Doptimize=ReleaseFast -Dversion-string="$VERSION")

for destination in "${DESTINATIONS[@]}"; do
    echo "==> xcodebuild $ACTION ($destination)"
    xcodebuild \
        -project "$ROOT/MaggieMobile/MaggieMobile.xcodeproj" \
        -scheme MaggieMobile \
        -destination "$destination" \
        -derivedDataPath "$ROOT/MaggieMobile/build" \
        CODE_SIGNING_ALLOWED=NO \
        "$ACTION"
done
