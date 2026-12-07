#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Build build/VMqemu3d-Tools.img: the disk VMqemu3d attaches to a machine as a USB drive. HFS+ with an Apple
# partition map, so Mac OS X 10.6 mounts it on the desktop. It holds the guest agent and its installer.
#   sh scripts/build-tools.sh            (PT_AGENT=<file> to use another build of the agent)
# PT_AGENT: guest/agent/pt-agent.m built for 10.6 x86_64; product/tools/pt-agent is that build, committed because
# building it needs the 10.6 SDK (in a 10.6 guest with Xcode:
#   gcc -std=c99 -O2 -Wall -arch x86_64 -mmacosx-version-min=10.6 -o pt-agent pt-agent.m -framework AppKit -framework Foundation)
set -eu
cd "$(dirname "$0")/.."
PT_AGENT=${PT_AGENT:-product/tools/pt-agent}
[ -x "$PT_AGENT" ] || { echo "build-tools: no guest agent at $PT_AGENT"; exit 1; }
file "$PT_AGENT" | grep -q "x86_64" || { echo "build-tools: $PT_AGENT is not an x86_64 Mach-O"; exit 1; }
T=$(mktemp -d)
mkdir -p "$T/VMqemu3d Tools"
cp "$PT_AGENT" "$T/VMqemu3d Tools/pt-agent"
cp "product/tools/Install VMqemu3d Tools.command" "product/tools/Uninstall VMqemu3d Tools.command" "$T/VMqemu3d Tools/"
chmod 755 "$T/VMqemu3d Tools/"*.command "$T/VMqemu3d Tools/pt-agent"
cat > "$T/VMqemu3d Tools/Read Me.txt" <<'EOF'
VMqemu3d Tools

Double-click "Install VMqemu3d Tools.command". Terminal opens and asks for your password once.

After that:
- Copy and paste text between Mac OS X and your Mac, both ways.
- Drop files onto the VMqemu3d window: they arrive on this Desktop.
- On the Mac, Machine > Get File from Guest copies a file from here.
- SSH from the Mac works: VMqemu3d shows the command for this machine.

To remove them, double-click "Uninstall VMqemu3d Tools.command".
EOF
mkdir -p build
rm -f build/VMqemu3d-Tools.img build/VMqemu3d-Tools.dmg build/VMqemu3d-Tools.cdr
hdiutil create -quiet -fs HFS+ -volname "VMqemu3d Tools" -layout SPUD -size 8m -format UDRW \
    -srcfolder "$T/VMqemu3d Tools" build/VMqemu3d-Tools.dmg
hdiutil convert -quiet build/VMqemu3d-Tools.dmg -format UDTO -o build/VMqemu3d-Tools.cdr
mv build/VMqemu3d-Tools.cdr build/VMqemu3d-Tools.img
rm -f build/VMqemu3d-Tools.dmg
rm -rf "$T"
echo "build-tools: build/VMqemu3d-Tools.img ($(du -h build/VMqemu3d-Tools.img | cut -f1)), agent md5 $(md5 -q "$PT_AGENT")"
