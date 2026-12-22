#!/bin/bash
# VMqemu3d Tools for Mac OS X 10.6.8 and later: double-click in the guest (Terminal asks for an administrator password once).
#  - the VMqemu3d agent (pt-agent): clipboard text both ways, files dropped onto the VMqemu3d window arrive on the
#    Desktop, Get File from Guest copies a guest file to the Mac.  It runs in every user's session after login.
#  - Remote Login (SSH) is turned on, so `ssh -p <port> <user>@127.0.0.1` works from the Mac (the port is in VMqemu3d).
#  - AppleGVA allowSingleGPU, so the video decode framework considers the HD 5870 (a single AMD GPU).
#  - OS X 10.9 and later: Wine Mavericks.app in /Applications (Wine 11.23 for 10.9, from this disk).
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

# Wine Mavericks.app (OS X 10.9 and later): built here, because osacompile has to run on the system that runs the
# app, with the Wine release from this disk bundled inside it. It replaces only a copy these Tools installed (marker
# file in Resources); a Wine Mavericks.app built or installed another way is left alone.
W="Wine Mavericks"
APPW="/Applications/Wine Mavericks.app"
MARK="Contents/Resources/installed-by-vmqemu3d-tools"
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
MINOR=$(sw_vers -productVersion | cut -d. -f2)
TARBALL=$(ls "$W"/wine-*.tar.xz 2>/dev/null | head -1)
if [ -n "$TARBALL" ] && [ "${MINOR:-0}" -ge 9 ]; then
    if [ -e "$APPW" ] && [ ! -f "$APPW/$MARK" ]; then
        echo "Wine Mavericks: keeping the Wine Mavericks.app already in Applications (not installed by these Tools)."
    else
        echo "Installing Wine Mavericks.app in Applications (about 900 MB; this takes a few minutes)."
        B=$(sudo mktemp -d "/Applications/.wine-mavericks.XXXXXX")
        sudo bash "$W/launcher/build-app.sh" -o "$B" -w "$TARBALL" >/dev/null
        basename "$TARBALL" | sudo tee "$B/Wine Mavericks.app/$MARK" >/dev/null
        sudo chown -R root:admin "$B/Wine Mavericks.app"
        sudo rm -rf "$APPW"
        sudo mv "$B/Wine Mavericks.app" "$APPW"
        sudo rmdir "$B"
        if [ -x "$LSREG" ]; then "$LSREG" -f "$APPW" || true; fi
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
echo "You can eject the VMqemu3d Tools disk now."
