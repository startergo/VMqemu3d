#!/bin/bash
# Configure, build and install QEMU 10.0.12-utm (x86_64 and aarch64 softmmu) from a tree prepared by
# scripts/prepare-qemu.sh (UTM 5.0.8's patch plus patches/series [qemu]).
#   QEMU_SRC     source tree (default $VMQ/src/qemu-10.0.12-utm); the build directory is QEMU_SRC/build
#   QEMU_PREFIX  install prefix (default $VMQ/prefix-qemu)
#   QEMU_BUILD   build directory under QEMU_SRC (default build); QEMU_CONFIG_EXTRA: more configure arguments
#                (the ASan build: QEMU_BUILD=build-asan QEMU_PREFIX=$VMQ/prefix-qemu-asan QEMU_CONFIG_EXTRA=--enable-asan)
# Needs libepoxy and virglrenderer in $VMQ/prefix (scripts/build-epoxy.sh, then scripts/build-virgl.sh).
#   R5XX_OPTICS  liboptics-r5xx.a, the ati-r5xx-stub 3D executor (default $VMQ/r5xx/build/liboptics-r5xx.a, built
#                with r5xx/build-lib.sh when missing); set as the r5xx_optics meson option, which configure does not
#                know.  R5XX_OPTICS= (empty) builds the stub without it.
#   EG_OPTICS    true: ati-evergreen-stub draws on the same library (r5xx/optics/eg_exec.c) instead of
#                ati-evergreen-metal.m (default false)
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
R5XX_OPTICS=${R5XX_OPTICS-$VMQ/r5xx/build/liboptics-r5xx.a}
if [ -n "$R5XX_OPTICS" ]; then
    if [ ! -f "$R5XX_OPTICS" ] && [ "$R5XX_OPTICS" = "$VMQ/r5xx/build/liboptics-r5xx.a" ]; then
        "$VMQ/r5xx/build-lib.sh"
    fi
    [ -f "$R5XX_OPTICS" ] || { echo "build-qemu: no $R5XX_OPTICS"; exit 1; }
fi
./pyvenv/bin/meson configure -Dr5xx_optics="$R5XX_OPTICS" -Deg_optics="${EG_OPTICS:-false}" .
ninja
ninja install
