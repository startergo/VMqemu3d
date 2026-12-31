#!/bin/bash
# VMqemu3d Tools for Mac OS X 10.6.8 and later: double-click in the guest (Terminal asks for an administrator password once).
#  - the VMqemu3d agent (pt-agent): clipboard text both ways, files dropped onto the VMqemu3d window arrive on the
#    Desktop, Get File from Guest copies a guest file to the Mac.  It runs in every user's session after login.
#  - Remote Login (SSH) is turned on, so `ssh -p <port> <user>@127.0.0.1` works from the Mac (the port is in VMqemu3d).
#  - AppleGVA allowSingleGPU, so the video decode framework considers the HD 5870 (a single AMD GPU).
#  - OS X 10.9 and later: Wine Mavericks.app in /Applications (Wine 11.23 for 10.9, from this disk).
#  - OS X 10.9: H.264 decoding on the Mac (vmq3d-avd in place of Apple's AMDRadeonVADriver, Apple's kept beside it).
#  - OS X 10.9.5: a fix for a fault in Apple's Radeon GL driver that stops some 3D programs (gld-inline-patch.sh).
# SPDX-License-Identifier: GPL-2.0-or-later
set -e
cd "$(dirname "$0")"
DIR="/Library/Application Support/VMqemu3d Tools"
LABEL=com.startergo.vmqemu3d.agent
PLIST="/Library/LaunchAgents/$LABEL.plist"

echo "Installing VMqemu3d Tools (an administrator password is needed once)."
sudo -v
sudo mkdir -p "$DIR"
sudo cp pt-agent "$DIR/pt-agent"
sudo chown root:wheel "$DIR/pt-agent"
sudo chmod 755 "$DIR/pt-agent"
sudo tee "$PLIST" >/dev/null <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key><array><string>$DIR/pt-agent</string></array>
    <key>LimitLoadToSessionType</key><string>Aqua</string>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
    <key>StandardOutPath</key><string>/tmp/vmqemu3d-agent.log</string>
    <key>StandardErrorPath</key><string>/tmp/vmqemu3d-agent.log</string>
</dict>
</plist>
EOF
sudo chown root:wheel "$PLIST"
sudo chmod 644 "$PLIST"

# a per-user agent from an earlier test install would run twice: stop and remove it
for OLD in ~/Library/LaunchAgents/org.mesa-metal-host.pt-agent.plist ~/Library/LaunchAgents/com.startergo.vmqemu3d.agent.dev.plist; do
    if [ -f "$OLD" ]; then launchctl unload "$OLD" 2>/dev/null || true; rm -f "$OLD"; fi
done

# start it in this session now (later sessions start it at login)
launchctl unload "$PLIST" 2>/dev/null || true
launchctl load "$PLIST"

echo "Turning on Remote Login (SSH)."
sudo systemsetup -setremotelogin on >/dev/null 2>&1 || sudo launchctl load -w /System/Library/LaunchDaemons/ssh.plist 2>/dev/null || true

# AppleGVA (VideoDecodeAcceleration) skips the GPU decoder when the Mac has a single AMD GPU, as this machine does,
# unless allowSingleGPU is set. Machine-wide (any-user domain), so every account gets it. Sandboxed apps
# (QuickTime Player) cannot read com.apple.AppleGVA's file in /Library/Preferences, but they do read the any-user
# global domain, where AppleGVA's lookup falls back to, so the key goes there as well.
echo "Letting the video decode framework use the HD 5870 (AppleGVA allowSingleGPU)."
sudo defaults write /Library/Preferences/com.apple.AppleGVA allowSingleGPU -bool YES
sudo chmod 644 /Library/Preferences/com.apple.AppleGVA.plist
sudo defaults write /Library/Preferences/.GlobalPreferences allowSingleGPU -bool YES
sudo chmod 644 /Library/Preferences/.GlobalPreferences.plist

# H.264 decoding on the Mac (OS X 10.9): Apple's AMD decoder plugin refuses the HD 5870 and its UVD path would hang
# the emulated GPU, so vmq3d-avd takes its place: it hands each frame to the Mac (VideoToolbox) and uses the guest's
# own Apple plugin, kept as AMDRadeonVADriver.real, for the rest.  Only over the Apple binary it was built against
# (10.9.5, md5 below); any other is left alone.
AVD="/System/Library/Extensions/AMDRadeonVADriver.bundle/Contents/MacOS"
AVD_APPLE=30cd3a154ff87e44f60505ce7a446264
if [ -f vmq3d-avd ] && [ "$(sw_vers -productVersion | cut -d. -f2)" = 9 ] && [ -d "$AVD" ]; then
    if [ -f "$AVD/AMDRadeonVADriver.real" ] && [ "$(md5 -q "$AVD/AMDRadeonVADriver.real")" = "$AVD_APPLE" ]; then
        sudo cp vmq3d-avd "$AVD/AMDRadeonVADriver"
        echo "H.264 decoding on the Mac: updated."
    elif [ "$(md5 -q "$AVD/AMDRadeonVADriver" 2>/dev/null)" = "$AVD_APPLE" ]; then
        sudo mv "$AVD/AMDRadeonVADriver" "$AVD/AMDRadeonVADriver.real"
        sudo cp vmq3d-avd "$AVD/AMDRadeonVADriver"
        echo "H.264 decoding on the Mac: installed (Apple's decoder plugin kept as AMDRadeonVADriver.real)."
    else
        echo "H.264 decoding on the Mac: skipped (this AMDRadeonVADriver is not the 10.9.5 one it was made for)."
    fi
    sudo chown root:wheel "$AVD/AMDRadeonVADriver"
    sudo chmod 755 "$AVD/AMDRadeonVADriver"
fi

# Apple's 10.9.5 Radeon GL driver stops a program when its command list fills up in the middle of a small draw;
# gld-inline-patch.sh corrects the driver in place (only that exact file; Apple's is kept in $DIR).
if [ -f gld-inline-patch.sh ] && [ -d /System/Library/Extensions/AMDRadeonX3000GLDriver.bundle ]; then
    echo "Radeon GL driver fix: $(bash gld-inline-patch.sh apply || true)."
fi

# Wine Mavericks.app (OS X 10.9 and later): built here, because osacompile has to run on the system that runs the
# app, with the Wine release from this disk bundled inside it. It replaces the copy in Applications. A copy that these
# Tools did not install (no marker file in Resources) goes to the Trash. The programs' own apps start the Wine that the
# settings name, so the new one is entered there. Bottles stay as they are.
W="Wine Mavericks"
APPW="/Applications/Wine Mavericks.app"
MARK="Contents/Resources/installed-by-vmqemu3d-tools"
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
MINOR=$(sw_vers -productVersion | cut -d. -f2)
TARBALL=$(ls "$W"/wine-*.tar.xz 2>/dev/null | head -1)
WINE_OLD=""
if [ -n "$TARBALL" ] && [ "${MINOR:-0}" -ge 9 ]; then
    if pgrep -x wineserver >/dev/null; then
        # a bottle that is in use must not change to another Wine
        WINE_OLD="Windows programs are running"
    else
        echo "Installing Wine Mavericks.app in Applications (about 900 MB; this takes a few minutes)."
        B=$(sudo mktemp -d "/Applications/.wine-mavericks.XXXXXX")
        sudo bash "$W/launcher/build-app.sh" -o "$B" -w "$TARBALL" >/dev/null
        basename "$TARBALL" | sudo tee "$B/Wine Mavericks.app/$MARK" >/dev/null
        sudo chown -R root:admin "$B/Wine Mavericks.app"
        if [ -e "$APPW" ] && [ ! -f "$APPW/$MARK" ]; then
            OLD="$HOME/.Trash/Wine Mavericks $(date +%Y-%m-%d-%H%M%S).app"
            mkdir -p "$HOME/.Trash"
            sudo mv "$APPW" "$OLD"
            echo "The Wine Mavericks.app that was in Applications is in the Trash now."
        fi
        sudo rm -rf "$APPW"
        sudo mv "$B/Wine Mavericks.app" "$APPW"
        sudo rmdir "$B"
        if [ -x "$LSREG" ]; then "$LSREG" -f "$APPW" || true; fi
        bash "$APPW/Contents/Resources/winelauncher.sh" wine-path >/dev/null || true
    fi
fi

echo
echo "VMqemu3d Tools are installed."
echo "  Clipboard: copy here, paste on the Mac, and the other way."
echo "  Files: drop them onto the VMqemu3d window (they arrive on this Desktop); Machine > Get File from Guest on the Mac."
echo "  SSH: from the Mac, the command VMqemu3d shows for this machine."
if [ -d "/Applications/Wine Mavericks.app" ]; then
    echo "  Windows programs: open Wine Mavericks in Applications, or drop an .exe onto it."
fi
if [ -n "$WINE_OLD" ]; then
    echo
    echo "Wine was NOT updated: $WINE_OLD. Quit them, then open this installer again."
else
    echo "You can eject the VMqemu3d Tools disk now."
fi
