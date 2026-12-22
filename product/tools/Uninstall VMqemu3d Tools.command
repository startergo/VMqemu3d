#!/bin/bash
# Remove VMqemu3d Tools (Remote Login is left as it is: System Preferences > Sharing).
# SPDX-License-Identifier: GPL-2.0-or-later
LABEL=com.startergo.vmqemu3d.agent
PLIST="/Library/LaunchAgents/$LABEL.plist"
launchctl unload "$PLIST" 2>/dev/null || true
sudo rm -f "$PLIST"
sudo rm -rf "/Library/Application Support/VMqemu3d Tools"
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
