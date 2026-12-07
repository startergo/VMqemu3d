#!/bin/bash
# Remove VMqemu3d Tools (Remote Login is left as it is: System Preferences > Sharing).
# SPDX-License-Identifier: GPL-2.0-or-later
LABEL=com.startergo.vmqemu3d.agent
PLIST="/Library/LaunchAgents/$LABEL.plist"
launchctl unload "$PLIST" 2>/dev/null || true
sudo rm -f "$PLIST"
sudo rm -rf "/Library/Application Support/VMqemu3d Tools"
echo "VMqemu3d Tools removed. Remote Login stays as set in System Preferences > Sharing."
