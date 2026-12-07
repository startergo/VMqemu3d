#!/bin/bash
# UTM virglrenderer (macos-next) with the vtest server, EGL only, into the prefix.
set -e
. "$(dirname "$0")/env.sh"
# libepoxy: the prefix's (scripts/build-epoxy.sh) — the same copy QEMU links; one libepoxy per process
[ -f "$VMQ/prefix/lib/pkgconfig/epoxy.pc" ] || { echo "no epoxy.pc in the prefix: run scripts/build-epoxy.sh"; exit 1; }
cd "$VMQ/src"
[ -d virglrenderer ] || git clone -q -b macos-next https://github.com/utmapp/virglrenderer.git
git -C virglrenderer log -1 --format='virglrenderer %h %cd %s'
rm -rf build-virgl
meson setup build-virgl virglrenderer --prefix="$VMQ/prefix" --buildtype=release \
  -Dplatforms=egl -Dvtest=true -Dvenus=false -Dneptune=false -Dtests=false -Dvideo=false
ninja -C build-virgl install
