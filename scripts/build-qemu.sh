#!/bin/bash
# Configure, build and install QEMU 10.0.12-utm (x86_64 and aarch64 softmmu) from a tree prepared by
# scripts/prepare-qemu.sh (UTM 5.0.8's patch plus patches/series [qemu]).
#   QEMU_SRC     source tree (default $VMQ/src/qemu-10.0.12-utm); the build directory is QEMU_SRC/build
#   QEMU_PREFIX  install prefix (default $VMQ/prefix-qemu)
#   QEMU_BUILD   build directory under QEMU_SRC (default build); QEMU_CONFIG_EXTRA: more configure arguments
#                (the ASan build: QEMU_BUILD=build-asan QEMU_PREFIX=$VMQ/prefix-qemu-asan QEMU_CONFIG_EXTRA=--enable-asan)
# Needs libepoxy and virglrenderer in $VMQ/prefix (scripts/build-epoxy.sh, then scripts/build-virgl.sh).
#   R5XX_OPTICS  development only, not part of VMqemu3d: path of a liboptics-r5xx.a (Ptolemy's Optics library as
#                ported to the X1600 reference device, kept outside this repo) to link as the ati-r5xx-stub 3D
#                executor; set as the r5xx_optics meson option.  Default empty: the app never creates that device, and
#                its HD 5870 draws through ati-evergreen-metal.m.
#   EG_OPTICS    with R5XX_OPTICS, true: ati-evergreen-stub draws on that library instead (default false)
#   HVDBT_ENGINE the hybrid x86 engine package (VirtualIntelMacOnAppleSilicon HybridHypervisor, built by its
#                scripts/build-hybrid-engine: the directory holding .build/release/libEngine.a); set as the
#                hvdbt_engine meson option, switched on at run time by LC_HVDBT=1.  Default empty: not linked.
set -e
. "$(dirname "$0")/env.sh"
[ -f "$VMQ/prefix/lib/pkgconfig/epoxy.pc" ] || { echo "no epoxy.pc in the prefix: run scripts/build-epoxy.sh"; exit 1; }
export PKG_CONFIG_PATH=$VMQ/prefix/lib/pkgconfig:$PKG_CONFIG_PATH
# GNU ar (Homebrew binutils) writes archives ld64 rejects as misaligned
export AR=/usr/bin/ar RANLIB=/usr/bin/ranlib
cd "${QEMU_SRC:-$VMQ/src/qemu-10.0.12-utm}"
# keep build dir (incremental)
mkdir -p "${QEMU_BUILD:-build}" && cd "${QEMU_BUILD:-build}"
../configure --prefix="${QEMU_PREFIX:-$VMQ/prefix-qemu}" --target-list=x86_64-softmmu,aarch64-softmmu \
  --enable-opengl --enable-virglrenderer --enable-vnc --enable-slirp \
  --disable-sdl --disable-gtk --disable-docs --disable-werror --disable-spice --disable-fuse --disable-fuse-lseek \
  ${QEMU_CONFIG_EXTRA:-}
R5XX_OPTICS=${R5XX_OPTICS:-}
if [ -n "$R5XX_OPTICS" ]; then
    [ -f "$R5XX_OPTICS" ] || { echo "build-qemu: no $R5XX_OPTICS"; exit 1; }
fi
HVDBT_ENGINE=${HVDBT_ENGINE:-}
if [ -n "$HVDBT_ENGINE" ]; then
    [ -f "$HVDBT_ENGINE/.build/release/libEngine.a" ] || { echo "build-qemu: no $HVDBT_ENGINE/.build/release/libEngine.a"; exit 1; }
fi
./pyvenv/bin/meson configure -Dr5xx_optics="$R5XX_OPTICS" -Deg_optics="${EG_OPTICS:-false}" -Dhvdbt_engine="$HVDBT_ENGINE" .
ninja
ninja install
