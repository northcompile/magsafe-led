#!/bin/bash
# Removes the service and gives the LED back to macOS.
set -uo pipefail
LABEL=local.magsafe-led
sudo -v || { echo "Nothing was removed: the password is needed."; exit 1; }
sudo launchctl bootout system/$LABEL 2>/dev/null
sudo rm -f /Library/LaunchDaemons/$LABEL.plist /Library/PrivilegedHelperTools/magsafe-led \
    /usr/local/bin/magsafe-led /var/log/magsafe-led.log "/Library/Application Support/MagsafeLED/state"
sudo rmdir "/Library/Application Support/MagsafeLED" 2>/dev/null
pkill -x MagsafeLED
rm -rf "/Applications/MagSafe LED.app"
echo "Removed."
