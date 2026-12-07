#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# liboptics-r5xx.a: Optics' draw decoder (R500 port) + Metal executor + r5xx_exec frontend services, for the QEMU
# ati-r5xx-stub (linked with -lc++ -framework Metal -framework Foundation -framework QuartzCore).
# Flags as Ptolemy tools/build-optics.sh (ARC, C11 / C++17).
set -eu
cd "$(dirname "$0")"
P=optics; O=${O:-build}; mkdir -p "$O"
# XCFLAGS: extra flags for every object (O=build-asan XCFLAGS="-fsanitize=address -g" for the ASan library)
X=${XCFLAGS:-}
CF="-std=c11 -D_DARWIN_C_SOURCE -O2 -Wall -Wextra -Werror $X -I$P -I$P/foundation"
objs=""
for f in r5xx_exec eg_exec options draw r300_state pixel address io timeline diagnostics diagnostics_io foundation/pm4 foundation/msaa \
         foundation/resolve foundation/primitive foundation/shader_decode foundation/shader_eval foundation/shader_msl; do
    o="$O/$(echo "$f" | tr / _).o"; clang $CF -c "$P/$f.c" -o "$o"; objs="$objs $o"
done
clang -fobjc-arc -O2 -Wall -Wextra -Werror $X -I"$P" -I"$P/foundation" -c "$P/foundation/surface_metal.m" -o "$O/surface_metal.o"
for f in renderer frontend_metal diagnostics_metal; do
    clang++ -std=c++17 -fobjc-arc -O2 -Wall -Wextra -Werror $X -I"$P" -I"$P/foundation" -c "$P/$f.mm" -o "$O/$f.o"
done
rm -f "$O/liboptics-r5xx.a"
/usr/bin/libtool -static -o "$O/liboptics-r5xx.a" $objs "$O/surface_metal.o" "$O/renderer.o" "$O/frontend_metal.o" "$O/diagnostics_metal.o"
echo "$O/liboptics-r5xx.a"
