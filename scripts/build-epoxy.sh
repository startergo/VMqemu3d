#!/bin/bash
# UTM libepoxy (macos-venus) into the prefix, compiled against the ANGLE headers that libepoxy will load at run time.
# Its registry carries EGL_ANGLE_device_metal, so <epoxy/egl.h> defines EGL_METAL_DEVICE_ANGLE and QEMU's
# egl-helpers.c compiles the ANGLE Metal device query (Homebrew's libepoxy lacks it: RESULTS 2026-11-20).
# Build order: this, then scripts/build-virgl.sh and scripts/build-qemu.sh (both take epoxy from the prefix).
#   ANGLE_INC  ANGLE include directory (default: Homebrew angle's)
set -e
cd "$(dirname "$0")/.."; VMQ=$PWD
ANGLE_INC=${ANGLE_INC:-$(brew --prefix angle)/include}
cd src
[ -d libepoxy ] || git clone -q -b macos-venus https://github.com/utmapp/libepoxy.git libepoxy
git -C libepoxy log -1 --format='libepoxy %h %cd %s'
rm -rf build-epoxy
meson setup build-epoxy libepoxy "-Dc_args=-I$ANGLE_INC" -Degl=yes -Dx11=false -Dglx=no -Dtests=false \
  --prefix="$VMQ/prefix" --buildtype=release
ninja -C build-epoxy install
grep -q EGL_METAL_DEVICE_ANGLE "$VMQ/prefix/include/epoxy/egl_angle_ext_generated.h"
# <epoxy/egl.h> includes <EGL/eglplatform.h> (and <KHR/khrplatform.h>): install ANGLE's next to it, so virglrenderer
# and QEMU compile against the same headers without a Homebrew EGL in the include path
mkdir -p "$VMQ/prefix/include" && cp -R "$ANGLE_INC/EGL" "$ANGLE_INC/KHR" "$VMQ/prefix/include/"
