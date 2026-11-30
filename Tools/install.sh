#!/bin/bash
# Build a Release copy of RLS for Mac Catalyst and install it into /Applications.
#
# This is an optimized Release build without the debugger (get-task-allow) entitlement.
# HomeKit apps on the Mac can't use Developer ID signing, so it is still development-
# signed: it runs only on your registered Mac until your Apple Development
# certificate or the provisioning profile expires (about a year). Re-run this
# script to renew it. Your HomeKit automations keep running on the home hub either way.
#
# Usage: Tools/install.sh            (installs to /Applications)
#        INSTALL_DIR=~/Applications Tools/install.sh
set -euo pipefail

cd "$(dirname "$0")/.."
INSTALL_DIR="${INSTALL_DIR:-/Applications}"
BUILD_DIR="build/install"
LOG="build/install.log"
APP="$BUILD_DIR/Build/Products/Release-maccatalyst/RLS.app"

command -v xcodegen >/dev/null || { echo "xcodegen not found: brew install xcodegen" >&2; exit 1; }
[[ -f Config/Local.xcconfig ]] || { echo "Missing Config/Local.xcconfig (copy Config/Local.xcconfig.example and set DEVELOPMENT_TEAM)" >&2; exit 1; }

echo "==> Generating project"
xcodegen generate --quiet

echo "==> Building Release (Mac Catalyst)"
rm -rf "$BUILD_DIR"
mkdir -p build
if ! xcodebuild -project RLS.xcodeproj -scheme RLS -configuration Release \
        -destination 'platform=macOS,variant=Mac Catalyst' \
        -derivedDataPath "$BUILD_DIR" -allowProvisioningUpdates \
        CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
        build >"$LOG" 2>&1; then
    grep -E "error:" "$LOG" >&2 || tail -20 "$LOG" >&2
    echo "Build failed; full log: $LOG" >&2
    exit 1
fi
codesign --verify --strict "$APP"

# Stop only the installed copy (matched by path), not e.g. a debug run from Xcode.
if pgrep -qf "$INSTALL_DIR/RLS.app/Contents/MacOS/RLS"; then
    echo "==> Quitting running RLS"
    pkill -TERM -f "$INSTALL_DIR/RLS.app/Contents/MacOS/RLS" || true
    sleep 1
fi

echo "==> Installing to $INSTALL_DIR/RLS.app"
mkdir -p "$INSTALL_DIR"
rm -rf "$INSTALL_DIR/RLS.app"
ditto "$APP" "$INSTALL_DIR/RLS.app"

profile_expiry=$(security cms -D -i "$INSTALL_DIR/RLS.app/Contents/embedded.provisionprofile" 2>/dev/null \
    | plutil -extract ExpirationDate raw - 2>/dev/null || echo "unknown")
signer=$(codesign -dvv "$INSTALL_DIR/RLS.app" 2>&1 | sed -n 's/^Authority=\(Apple Development: .*\)/\1/p' | head -1)
cert_expiry=$(security find-certificate -a -c "$signer" -p 2>/dev/null \
    | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2 || true)

echo
echo "Installed RLS.app"
echo "  Signed by:           ${signer:-unknown}"
echo "  Certificate expires: ${cert_expiry:-unknown}"
echo "  Profile expires:     $profile_expiry"
echo "Re-run Tools/install.sh before the earlier of those dates."
