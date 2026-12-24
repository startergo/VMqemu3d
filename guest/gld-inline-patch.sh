#!/bin/bash
# gld-inline-patch.sh (run in the guest, needs sudo): make Apple's 10.9.5 Radeon HD 5000/6000 GL driver reserve enough
# room before a program writes its vertices.
# SPDX-License-Identifier: GPL-2.0-or-later
#
#   bash gld-inline-patch.sh           apply   (Apple's file c3bf51ec... -> patched 7c6b0fc4..., Apple's file kept)
#   bash gld-inline-patch.sh status    which one is installed
#   bash gld-inline-patch.sh revert    put Apple's file back
#
# The fault (also on a real HD 5770): small draws from client memory put their vertices in a buffer that belongs to the
# current command list. If the list fills up between the vertices and the draw command, the driver submits it, the
# draw lands in the new list without its vertices, and the kernel stops the program: "The graphics driver has
# encountered internal error 0x0, 0xfffffffc". 3DMark Vantage's GPU Particles test hits it within a second or two.
# The driver does check the room before the vertices are written, but asks for too little. x86_64 / i386 addresses:
#   0x2117ab / 0x239279   token list      0x14 bytes -> 0x78
#   0x2117c5 / 0x239294   command stream  0xb4 bytes -> 0x1000
# The other bytes keep the code signature consistent without developer tools: the SHA-1 of each changed page, and
# the signature marked ad hoc (Apple's certificate part no longer matches a changed file). The size stays the same.
# Programs that are already running keep the old driver until they are opened again.
set -e
D=/System/Library/Extensions/AMDRadeonX3000GLDriver.bundle/Contents/MacOS/AMDRadeonX3000GLDriver
BK="/Library/Application Support/VMqemu3d Tools/AMDRadeonX3000GLDriver.apple"
STOCK=c3bf51ececcaecefb6f0eb781dafba13
PATCHED=7c6b0fc439359a877e3de95b0fc61261

sum() { md5 -q "$1" 2>/dev/null || echo none; }
put() { printf "$3" | dd of="$1" bs=1 seek="$2" conv=notrunc 2>/dev/null; }
# replaces the installed file by renaming, so that running programs keep the file they have open
install() {
    sudo cp "$1" "$D.new"
    sudo chown root:wheel "$D.new"; sudo chmod 755 "$D.new"
    [ "$(sum "$D.new")" = "$2" ] || { sudo rm -f "$D.new"; echo "REFUSED: the copy is not as expected"; exit 1; }
    sudo mv -f "$D.new" "$D"
}

m=$(sum "$D")
case "${1:-apply}" in
status)
    case $m in $STOCK) w="Apple's" ;; $PATCHED) w=patched ;; none) w="not on this system" ;; *) w=unknown ;; esac
    echo "GL driver $m ($w); Apple's file kept: $(sum "$BK")"
    ;;
apply)
    [ "$m" = $PATCHED ] && { echo "already patched"; exit 0; }
    [ "$m" = $STOCK ] || { echo "skipped (this AMDRadeonX3000GLDriver is not the 10.9.5 one the change was made for)"; exit 3; }
    if [ "$(sum "$BK")" != $STOCK ]; then
        sudo mkdir -p "$(dirname "$BK")"; sudo cp -p "$D" "$BK"
        [ "$(sum "$BK")" = $STOCK ] || { echo "REFUSED: could not keep a copy of Apple's file"; exit 1; }
    fi
    T=$(mktemp /tmp/gld-inline.XXXXXX); trap 'rm -f "$T"' EXIT
    cat "$D" > "$T"
    # x86_64: the two numbers, then the signature
    put "$T" 2172846 '\170'
    put "$T" 2172870 '\000\020'
    put "$T" 3075347 '\002'
    put "$T" 3086053 '\350\070\011\355\063\200\157\253\316\223\235\026\046\226\351\002\132\042\310\062'
    put "$T" 3091003 '\000\010'
    # i386
    put "$T" 5427835 '\170'
    put "$T" 5427861 '\000\020'
    put "$T" 6187235 '\002'
    put "$T" 6198741 '\214\370\175\102\130\065\311\252\244\332\036\051\023\075\316\214\007\346\261\014'
    put "$T" 6202991 '\000\010'
    [ "$(sum "$T")" = $PATCHED ] || { echo "REFUSED: the patched copy is not as expected"; exit 1; }
    install "$T" $PATCHED
    echo "patched"
    ;;
revert)
    [ "$m" = $STOCK ] && { echo "Apple's file is already installed"; exit 0; }
    [ "$m" = $PATCHED ] || { echo "skipped (the installed AMDRadeonX3000GLDriver is not the patched one)"; exit 3; }
    [ "$(sum "$BK")" = $STOCK ] || { echo "REFUSED: no copy of Apple's file at $BK"; exit 1; }
    install "$BK" $STOCK
    echo "Apple's file restored"
    ;;
*) echo "usage: $0 [apply|status|revert]"; exit 2 ;;
esac
