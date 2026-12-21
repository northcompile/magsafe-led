#!/bin/bash
# Installs the service. Runs as root: install-service.sh <user who may toggle the LED>
# Expects magsafe-led and local.magsafe-led.plist next to this script.
set -euo pipefail
[ "$(id -u)" -eq 0 ] && [ $# -eq 1 ] || { echo "usage (as root): install-service.sh <user>" >&2; exit 1; }
cd "$(dirname "$0")"

LABEL=local.magsafe-led
BIN=/Library/PrivilegedHelperTools/magsafe-led
PLIST=/Library/LaunchDaemons/$LABEL.plist
STATE_DIR="/Library/Application Support/MagsafeLED"

launchctl bootout system/$LABEL 2>/dev/null || true
install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools /usr/local/bin "$STATE_DIR"
install -o root -g wheel -m 755 magsafe-led "$BIN"
install -o root -g wheel -m 644 $LABEL.plist "$PLIST"
ln -sfn "$BIN" /usr/local/bin/magsafe-led
# Owned by the user, so that switching needs no password.
[ -e "$STATE_DIR/state" ] || echo d > "$STATE_DIR/state"
chown "$1" "$STATE_DIR/state"

launchctl enable system/$LABEL
for _ in 1 2 3 4 5; do
    launchctl bootstrap system "$PLIST" 2>/dev/null && break
    sleep 1
done
launchctl print system/$LABEL >/dev/null 2>&1 || { echo "The service did not start" >&2; exit 1; }
