#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Build build/VMqemu3d.app: the launcher (product/*.swift) plus the engine it starts, self-contained.
#   QEMU_PREFIX=prefix-qemu ANGLE_LIB=prefix-angle/lib [FIRMWARE=firmware] [VERSION=x.y.z] sh scripts/build-product.sh [--zip]
# QEMU_PREFIX: an installed build of this repo's QEMU tree (patches/series), the HD 5870 VBIOS among its
# share/qemu files; ANGLE_LIB: ANGLE's libEGL/libGLESv2 (prefix-angle, UTM's build); FIRMWARE: the AppleOvmfPkg
# firmware (default firmware/: OVMF_CODE-DEBUG.fd, OVMF_VARS-DEBUG.fd, README.md); VERSION: the app's version
# (default Info.plist's). The app is signed ad hoc and contains no Apple software.
set -eu
cd "$(dirname "$0")/.."
QEMU_PREFIX=${QEMU_PREFIX:-prefix-qemu}   # where scripts/build-qemu.sh installs
ANGLE_LIB=${ANGLE_LIB:-prefix-angle/lib}
FIRMWARE=${FIRMWARE:-firmware}
APP=${APP:-build/VMqemu3d.app}
# an empty bundle every time: no stale engine file, no stale extended attributes for codesign
rm -rf "$APP"
mkdir -p build/product/modules "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc -swift-version 5 -target arm64-apple-macos14 -O -module-cache-path "$PWD/build/product/modules" \
    -parse-as-library product/App.swift product/Engine.swift product/Keychain.swift product/QMP.swift product/CLI.swift product/NVRAM.swift product/Recovery.swift \
    -framework AppKit -framework SwiftUI -framework Security \
    -o "$APP/Contents/MacOS/VMqemu3d"
cp product/Info.plist "$APP/Contents/Info.plist"
if [ -n "${VERSION:-}" ]; then
    plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
    plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"
fi
# the icon: product/assets/app-icon-1024.png (snow leopard cubs photo, cropped at x 245) -> VMqemu3d.icns
if [ -f product/assets/app-icon-1024.png ]; then
    ICONSET=$(mktemp -d)/VMqemu3d.iconset
    mkdir -p "$ICONSET"
    for s in 16 32 128 256 512; do
        sips -z $s $s product/assets/app-icon-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
        sips -z $((s*2)) $((s*2)) product/assets/app-icon-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/VMqemu3d.icns"
    rm -rf "$(dirname "$ICONSET")"
fi
[ -f build/VMqemu3d-Tools.img ] && cp build/VMqemu3d-Tools.img "$APP/Contents/Resources/" || \
    echo "build-product: warning: no build/VMqemu3d-Tools.img (scripts/build-tools.sh): no clipboard or file sharing" >&2
python3 scripts/bundle-engine.py --prefix "$QEMU_PREFIX" --angle "$ANGLE_LIB" --firmware "$FIRMWARE" --app "$APP"
# VGABIOS_MAC=<file>: the HD 5870 Mac Edition ROM (Apple.HD5870.1024.100630.rom, md5 5f0fafe9...). Its EFI driver
# lights the card at boot and publishes the ATY,* properties the 10.6.4 DVD's ATI driver needs; the app passes it to
# the card as romfile when it is in the bundle (the PC ROM, vgabios-ati-hd5870.bin, otherwise). Not in the repo.
if [ -n "${VGABIOS_MAC:-}" ]; then
    [ "$(md5 -q "$VGABIOS_MAC")" = 5f0fafe9963e3da4a5ba023b07e7c134 ] ||
        { echo "build-product: $VGABIOS_MAC is not the HD 5870 Mac Edition ROM (md5 5f0fafe9...)" >&2; exit 1; }
    cp "$VGABIOS_MAC" "$APP/Contents/Resources/qemu/share/qemu/vgabios-ati-hd5870-mac.bin"
else
    echo "build-product: no VGABIOS_MAC: the HD 5870 uses the PC ROM (an installed system works; the 10.6.4 DVD's installer gets no display)" >&2
fi
[ -f "$APP/Contents/Resources/qemu/share/qemu/vgabios-ati-hd5870.bin" ] || \
    echo "build-product: warning: $QEMU_PREFIX has no vgabios-ati-hd5870.bin; the HD 5870 gets no VBIOS and Mac OS X falls back to software OpenGL" >&2
# the engine and its libraries come from this Mac's builds (Homebrew bottles: built for the running macOS): the app's
# LSMinimumSystemVersion is the highest minimum among them (and the launcher's own 14.0)
MINOS=$( (echo 14.0; for f in "$APP/Contents/Resources/qemu/bin/"* "$APP/Contents/Frameworks/"*.dylib; do
    otool -l "$f" | awk '/LC_BUILD_VERSION/{f=1} f&&/minos/{print $2; f=0}'; done) | sort -t. -k1,1n -k2,2n | tail -1)
plutil -replace LSMinimumSystemVersion -string "$MINOS" "$APP/Contents/Info.plist"
echo "build-product: needs macOS $MINOS"
# sign inside out: every dylib and engine binary, then the app
find "$APP/Contents/Frameworks" "$APP/Contents/Resources/qemu/bin" -type f -perm +111 -exec codesign --force --sign - {} \;
# a QEMU linked with the hybrid x86 engine (build-qemu.sh HVDBT_ENGINE) creates a Hypervisor.framework VM: it needs
# com.apple.security.hypervisor (an ad-hoc signature carries it on Apple silicon)
X86=$APP/Contents/Resources/qemu/bin/qemu-system-x86_64
if [ -f "$X86" ] && nm "$X86" 2>/dev/null | grep -q ' _engine_create$'; then
    ENT=$(mktemp -t hvdbt-ent).plist
    printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
        '<plist version="1.0"><dict><key>com.apple.security.hypervisor</key><true/></dict></plist>' > "$ENT"
    codesign --force --sign - --entitlements "$ENT" "$X86"
    rm -f "$ENT"
    # the app offers the engine (a per-machine switch, on by default) only when this key is set
    plutil -replace VMqemu3dHybridEngine -bool YES "$APP/Contents/Info.plist"
    # the engine is MIT: its notice travels with the binary
    [ -f src/hybrid-hypervisor/LICENSE ] && cp src/hybrid-hypervisor/LICENSE "$APP/Contents/Resources/HybridHypervisor-LICENSE.txt"
    # except Monitor/x87_patan.h (patch 0006), derived from QEMU's fpu_helper.c: LGPL-2.1-or-later
    [ -f src/qemu-10.0.12-utm/COPYING.LIB ] && cp src/qemu-10.0.12-utm/COPYING.LIB "$APP/Contents/Resources/HybridHypervisor-x87_patan-LGPL-2.1.txt"
    echo "build-product: qemu-system-x86_64 carries the hybrid engine: signed with com.apple.security.hypervisor"
fi
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
echo "build-product: $APP ($(du -sh "$APP" | cut -f1))"
if [ "${1:-}" = --zip ]; then
    V=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
    (cd build && rm -f "VMqemu3d-$V.zip" && ditto -c -k --keepParent VMqemu3d.app "VMqemu3d-$V.zip")
    echo "build-product: build/VMqemu3d-$V.zip"
fi
