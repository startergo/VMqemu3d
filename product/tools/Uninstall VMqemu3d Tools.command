#!/bin/bash
# Remove VMqemu3d Tools (Remote Login is left as it is: System Preferences > Sharing).
# SPDX-License-Identifier: GPL-2.0-or-later
cd "$(dirname "$0")"
LABEL=com.startergo.vmqemu3d.agent
PLIST="/Library/LaunchAgents/$LABEL.plist"
launchctl unload "$PLIST" 2>/dev/null || true
sudo rm -f "$PLIST"
# Apple's Radeon GL driver back first: its copy is in the folder removed next
DIR="/Library/Application Support/VMqemu3d Tools"
GLD=/System/Library/Extensions/AMDRadeonX3000GLDriver.bundle/Contents/MacOS/AMDRadeonX3000GLDriver
if [ -f gld-inline-patch.sh ] && [ -f "$DIR/AMDRadeonX3000GLDriver.apple" ]; then
    echo "Radeon GL driver: $(bash gld-inline-patch.sh revert)."
fi
if [ -f "$DIR/AMDRadeonX3000GLDriver.apple" ] && [ "$(md5 -q "$GLD")" != "$(md5 -q "$DIR/AMDRadeonX3000GLDriver.apple")" ]; then
    sudo rm -f "$DIR/pt-agent"
    echo "Apple's Radeon GL driver was not put back; its copy stays in $DIR."
else
    sudo rm -rf "$DIR"
fi
sudo defaults delete /Library/Preferences/com.apple.AppleGVA allowSingleGPU 2>/dev/null || true
sudo defaults delete /Library/Preferences/.GlobalPreferences allowSingleGPU 2>/dev/null || true
# Apple's AMD decoder plugin back in place of vmq3d-avd
AVD="/System/Library/Extensions/AMDRadeonVADriver.bundle/Contents/MacOS"
if [ -f "$AVD/AMDRadeonVADriver.real" ] && [ "$(md5 -q "$AVD/AMDRadeonVADriver.real")" = 30cd3a154ff87e44f60505ce7a446264 ]; then
    sudo mv "$AVD/AMDRadeonVADriver.real" "$AVD/AMDRadeonVADriver"
    echo "Apple's AMD decoder plugin restored."
fi
# Wine Mavericks.app only if these Tools installed it; bottles and program apps in the home folder stay.
APPW="/Applications/Wine Mavericks.app"
if [ -f "$APPW/Contents/Resources/installed-by-vmqemu3d-tools" ]; then
    sudo rm -rf "$APPW"
    echo "Wine Mavericks.app removed (bottles in ~/Library/Application Support/Wine Mavericks are kept)."
fi
echo "VMqemu3d Tools removed. Remote Login stays as set in System Preferences > Sharing."
