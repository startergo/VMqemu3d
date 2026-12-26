#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Build build/VMqemu3d-Tools.img: the disk VMqemu3d attaches to a machine as a USB drive. HFS+ with an Apple
# partition map, so Mac OS X 10.6 mounts it on the desktop. It holds the guest agent, its installer and Wine Mavericks.
#   sh scripts/build-tools.sh            (PT_AGENT=<file> to use another build of the agent)
# PT_AGENT: guest/agent/pt-agent.m built for 10.6 x86_64; product/tools/pt-agent is that build, committed because
# building it needs the 10.6 SDK (in a 10.6 guest with Xcode:
#   gcc -std=c99 -O2 -Wall -arch x86_64 -mmacosx-version-min=10.6 -o pt-agent pt-agent.m -framework AppKit -framework Foundation)
# Wine Mavericks (startergo/wine-mavericks) for OS X 10.9 guests: the release tarball and the sources of
# "Wine Mavericks.app" (launcher/), both pinned. The installer builds the app in the guest (osacompile must run on
# the system that runs the app). The guest cannot fetch them itself (its curl rejects GitHub's certificate chain).
#   WINE_TARBALL=<file>   use a local copy of the release tarball (checked against WINE_SHA256)
#   NO_WINE=1             build the disk without Wine (8 MB instead of ~190 MB)
set -eu
cd "$(dirname "$0")/.."
WINE_TAG=wine-11.23-mavericks-r112
WINE_ASSET=wine-11.23-mavericks-i386.tar.xz
WINE_SHA256=66d7fe1b599cb7c75736e871b682e229a371fce280f1745c4745f6900b17346d
WINE_COMMIT=94d38654245fccecf3aa78a2436eef568d292e4e   # the commit r112 was built from (patches 0001-0060, launcher)
WINE_TARBALL=${WINE_TARBALL:-build/cache/$WINE_TAG/$WINE_ASSET}
NO_WINE=${NO_WINE:-0}
PT_AGENT=${PT_AGENT:-product/tools/pt-agent}
# VMQ3D_AVD: guest/vda/vmq3d-avd.c built for 10.9 x86_64; product/tools/vmq3d-avd is that build, committed like the
# agent (in a 10.9 guest: clang -bundle -arch x86_64 -O2 -o vmq3d-avd guest/vda/vmq3d-avd.c -framework IOSurface
# -framework CoreFoundation, with guest/agent/pt-agent-abi.h beside it as ../agent/)
VMQ3D_AVD=${VMQ3D_AVD:-product/tools/vmq3d-avd}
[ -x "$PT_AGENT" ] || { echo "build-tools: no guest agent at $PT_AGENT"; exit 1; }
file "$PT_AGENT" | grep -q "x86_64" || { echo "build-tools: $PT_AGENT is not an x86_64 Mach-O"; exit 1; }
T=$(mktemp -d)
mkdir -p "$T/VMqemu3d Tools"
cp "$PT_AGENT" "$T/VMqemu3d Tools/pt-agent"
[ -f "$VMQ3D_AVD" ] && file "$VMQ3D_AVD" | grep -q "bundle x86_64" && cp "$VMQ3D_AVD" "$T/VMqemu3d Tools/vmq3d-avd"
cp "product/tools/Install VMqemu3d Tools.command" "product/tools/Uninstall VMqemu3d Tools.command" "$T/VMqemu3d Tools/"
cp guest/gld-inline-patch.sh "$T/VMqemu3d Tools/"
chmod 755 "$T/VMqemu3d Tools/"*.command "$T/VMqemu3d Tools/pt-agent"

if [ "$NO_WINE" != 1 ]; then
    if [ ! -f "$WINE_TARBALL" ]; then
        mkdir -p "$(dirname "$WINE_TARBALL")"
        curl -fL -o "$WINE_TARBALL.part" \
            "https://github.com/startergo/wine-mavericks/releases/download/$WINE_TAG/$WINE_ASSET" ||
            { rm -f "$WINE_TARBALL.part"; echo "build-tools: could not download $WINE_ASSET ($WINE_TAG): put it at" \
              "$WINE_TARBALL, pass WINE_TARBALL=<file>, or NO_WINE=1"; exit 1; }
        mv "$WINE_TARBALL.part" "$WINE_TARBALL"
    fi
    [ "$(shasum -a 256 "$WINE_TARBALL" | cut -d' ' -f1)" = "$WINE_SHA256" ] ||
        { echo "build-tools: $WINE_TARBALL is not $WINE_TAG's $WINE_ASSET (sha256 $WINE_SHA256)"; exit 1; }
    L=build/cache/wine-mavericks-$WINE_COMMIT
    if [ ! -f "$L/launcher/build-app.sh" ]; then
        rm -rf "$L"; mkdir -p "$L"
        git -C "$L" init -q
        git -C "$L" fetch -q --depth 1 https://github.com/startergo/wine-mavericks "$WINE_COMMIT"
        git -C "$L" checkout -q FETCH_HEAD
    fi
    W="$T/VMqemu3d Tools/Wine Mavericks"
    mkdir -p "$W/launcher"
    for f in main.applescript winelauncher.sh build-app.sh WineMavericks.icns README.md; do
        cp "$L/launcher/$f" "$W/launcher/"
    done
    chmod 755 "$W/launcher/build-app.sh" "$W/launcher/winelauncher.sh"
    cp "$WINE_TARBALL" "$W/$WINE_ASSET"
    cat > "$W/About Wine Mavericks.txt" <<EOF
Wine Mavericks: Wine 11.23 built for OS X 10.9 (32-bit), release $WINE_TAG, with "Wine Mavericks.app",
a double-click front end (bottles, program apps). "Install VMqemu3d Tools" builds the app in /Applications on
OS X 10.9 and later; on 10.6 it is skipped.

Wine is free software under the GNU LGPL 2.1 or later (https://www.winehq.org/license).
Source: https://github.com/startergo/wine-mavericks (commit $WINE_COMMIT: build scripts, the patches applied to
Wine's source, and launcher/), release https://github.com/startergo/wine-mavericks/releases/tag/$WINE_TAG.
EOF
fi
cat > "$T/VMqemu3d Tools/Read Me.txt" <<'EOF'
VMqemu3d Tools

Double-click "Install VMqemu3d Tools.command". Terminal opens and asks for your password once.

After that:
- Copy and paste text between Mac OS X and your Mac, both ways.
- Drop files onto the VMqemu3d window: they arrive on this Desktop.
- On the Mac, Machine > Get File from Guest copies a file from here.
- SSH from the Mac works: VMqemu3d shows the command for this machine.
- The video decode framework is allowed to use the HD 5870 (AppleGVA allowSingleGPU).
- On OS X 10.9: H.264 is decoded on the Mac (QuickTime Player and other video players); the uninstaller puts
  Apple's decoder plugin back.
- On OS X 10.9.5: a fault in Apple's Radeon graphics driver that stops some 3D programs is corrected; the
  uninstaller puts Apple's driver back.
- On OS X 10.9 and later: "Wine Mavericks" in Applications runs Windows programs (see the Wine Mavericks folder).

To remove them, double-click "Uninstall VMqemu3d Tools.command".
EOF
mkdir -p build
rm -f build/VMqemu3d-Tools.img build/VMqemu3d-Tools.dmg build/VMqemu3d-Tools.cdr
SIZE_MB=$(du -sm "$T/VMqemu3d Tools" | cut -f1)
SIZE_MB=$((SIZE_MB + SIZE_MB / 10 + 8))
hdiutil create -quiet -fs HFS+ -volname "VMqemu3d Tools" -layout SPUD -size ${SIZE_MB}m -format UDRW \
    -srcfolder "$T/VMqemu3d Tools" build/VMqemu3d-Tools.dmg
hdiutil convert -quiet build/VMqemu3d-Tools.dmg -format UDTO -o build/VMqemu3d-Tools.cdr
mv build/VMqemu3d-Tools.cdr build/VMqemu3d-Tools.img
rm -f build/VMqemu3d-Tools.dmg
rm -rf "$T"
echo "build-tools: build/VMqemu3d-Tools.img ($(du -h build/VMqemu3d-Tools.img | cut -f1)), agent md5 $(md5 -q "$PT_AGENT")"
