#!/bin/bash
# prepare-qemu.sh — unpack QEMU 10.0.12-utm, apply UTM 5.0.8's patch, then this repository's QEMU patches in
# patches/series order, into a new source tree.
#
# Usage: scripts/prepare-qemu.sh [DEST]      (default: $VMQ/src/qemu-10.0.12-utm; must not exist)
#   QEMU_TARBALL   default $VMQ/src/qemu-10.0.12-utm.tar.xz
#                  from https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/qemu-10.0.12-utm.tar.xz
#                  (the URL UTM 5.0.8's patches/sources lists)
#   UTM_PATCH      default $VMQ/src/UTM-5.0.8/patches/qemu-10.0.12-utm.patch
#                  (patches/qemu-10.0.12-utm.patch in a UTM 5.0.8 source checkout)
# UTM applies its patch with `patch -p1` (scripts/build_dependencies.sh); the patches here are applied with
# `git apply` with GIT_CEILING_DIRECTORIES, so a repository around DEST (this one, for src/) is never used.  Nothing is downloaded and an existing tree is never touched.
# Then build with: QEMU_SRC=DEST scripts/build-qemu.sh
set -euo pipefail
. "$(dirname "$0")/env.sh"
DEST="${1:-$VMQ/src/qemu-10.0.12-utm}"
TARBALL="${QEMU_TARBALL:-$VMQ/src/qemu-10.0.12-utm.tar.xz}"
UTMP="${UTM_PATCH:-$VMQ/src/UTM-5.0.8/patches/qemu-10.0.12-utm.patch}"
SERIES="$VMQ/patches/series"

[ -e "$DEST" ] && { echo "prepare-qemu: $DEST exists; give a new directory"; exit 1; }
[ -d "$(dirname "$DEST")" ] || { echo "prepare-qemu: no directory $(dirname "$DEST")"; exit 1; }
DEST="$(cd "$(dirname "$DEST")" && pwd)/$(basename "$DEST")"     # absolute: GIT_CEILING_DIRECTORIES needs it
[ -f "$TARBALL" ] || { echo "prepare-qemu: no $TARBALL (see the header of this script)"; exit 1; }
[ -f "$UTMP" ] || { echo "prepare-qemu: no $UTMP (see the header of this script)"; exit 1; }

TMP="$(mktemp -d "$(dirname "$DEST")/.prepare-qemu.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
tar xJf "$TARBALL" -C "$TMP"
SRC="$TMP/qemu-10.0.12-utm"
[ -d "$SRC" ] || { echo "prepare-qemu: $TARBALL has no qemu-10.0.12-utm/"; exit 1; }
patch -d "$SRC" -p1 -s < "$UTMP"
echo "prepare-qemu: UTM patch applied"

# the [qemu] section of series, in its order
n=0; sec=
while read -r p; do
    case "$p" in ''|\#*) continue ;; \[*\]) sec="$p"; continue ;; esac
    [ "$sec" = "[qemu]" ] || continue
    f="$VMQ/patches/$p"
    [ -f "$f" ] || { echo "prepare-qemu: series names $p, which is missing"; exit 1; }
    (cd "$SRC" && GIT_CEILING_DIRECTORIES="$TMP" git apply --whitespace=nowarn "$f") || { echo "prepare-qemu: $p does not apply"; exit 1; }
    echo "prepare-qemu: $p"
    n=$((n + 1))
done < "$SERIES"

mv "$SRC" "$DEST"
echo "prepare-qemu: $DEST ready ($n patches); build with: QEMU_SRC=$DEST scripts/build-qemu.sh"
