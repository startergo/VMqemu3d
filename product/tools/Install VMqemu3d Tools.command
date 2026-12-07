#!/bin/bash
# VMqemu3d Tools for Mac OS X 10.6.8: double-click in the guest (Terminal asks for an administrator password once).
#  - the VMqemu3d agent (pt-agent): clipboard text both ways, files dropped onto the VMqemu3d window arrive on the
#    Desktop, Get File from Guest copies a guest file to the Mac.  It runs in every user's session after login.
#  - Remote Login (SSH) is turned on, so `ssh -p <port> <user>@127.0.0.1` works from the Mac (the port is in VMqemu3d).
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

echo
echo "VMqemu3d Tools are installed."
echo "  Clipboard: copy here, paste on the Mac, and the other way."
echo "  Files: drop them onto the VMqemu3d window (they arrive on this Desktop); Machine > Get File from Guest on the Mac."
echo "  SSH: from the Mac, the command VMqemu3d shows for this machine."
echo "You can eject the VMqemu3d Tools disk now."
