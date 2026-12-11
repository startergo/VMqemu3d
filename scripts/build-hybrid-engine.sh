#!/bin/sh
# build-hybrid-engine.sh: the hybrid x86 engine (VirtualIntelMacOnAppleSilicon's HybridHypervisor, MIT) that
# patches/0084 links into qemu-system-x86_64.  Clones startergo/VirtualIntelMacOnAppleSilicon at the pinned commit
# into src/hybrid-hypervisor (untracked, like the QEMU tree) if it is not there, then builds its release library with
# the source tree's own script.  Prints the package directory to pass as build-qemu.sh's HVDBT_ENGINE:
#   HVDBT_ENGINE=$(sh scripts/build-hybrid-engine.sh) QEMU_BUILD=build-hvdbt QEMU_PREFIX=$PWD/prefix-qemu-hvdbt \
#       bash scripts/build-qemu.sh
# The engine runs only with LC_HVDBT=1 in QEMU's environment (the app passes its own environment on).
set -e
cd "$(dirname "$0")/.."
PIN=8665de27
SRC=src/hybrid-hypervisor
if [ ! -d "$SRC/.git" ]; then
    git clone -q --no-checkout https://github.com/startergo/VirtualIntelMacOnAppleSilicon.git "$SRC"
    git -C "$SRC" checkout -q -b vmqemu3d "$PIN"
fi
# this repo's changes to the engine (patches/hybrid-engine/, applied to the working tree once, in order)
for P in patches/hybrid-engine/*.patch; do
    [ -f "$P" ] || continue
    if git -C "$SRC" apply --check "$PWD/$P" 2>/dev/null; then git -C "$SRC" apply "$PWD/$P"
    elif ! git -C "$SRC" apply --reverse --check "$PWD/$P" 2>/dev/null; then echo "build-hybrid-engine: $P does not apply" >&2; exit 1; fi
done
OUT=$PWD/$SRC/Source/Build/HybridEngine
zsh "$SRC/Source/scripts/build-hybrid-engine" "$OUT" --library-only >&2
[ -f "$OUT/Package/.build/release/libEngine.a" ] || { echo "build-hybrid-engine: no libEngine.a" >&2; exit 1; }
echo "$OUT/Package"
