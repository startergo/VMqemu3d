#!/usr/bin/env python3
"""Copy a QEMU build and everything it loads into an app bundle, so the app runs on a Mac without Homebrew.

    python3 scripts/bundle-engine.py --prefix prefix-qemu-new --angle prefix-angle/lib \
        --firmware vm/fw/appleovmf --app build/VMqemu3d.app

Layout inside the app:
    Contents/Resources/qemu/bin/{qemu-system-x86_64,qemu-img}
    Contents/Resources/qemu/share/qemu/   the data files an x86_64 q35 machine needs (keymaps, option ROMs, ...)
    Contents/Resources/firmware/           OVMF_CODE.fd, OVMF_VARS.fd (AppleOvmfPkg) and their README
    Contents/Frameworks/                   every non-system dylib, ids and references rewritten to @rpath
ANGLE's libEGL/libGLESv2 are opened by libepoxy by name at run time (dlopen), so the launcher sets
DYLD_FALLBACK_LIBRARY_PATH to Contents/Frameworks; everything else resolves through the binaries' rpath.
"""
import argparse
import os
import re
import shutil
import subprocess
import sys

SYSTEM = ("/usr/lib/", "/System/")
# share/qemu: only what an x86_64 machine reads; the other architectures' firmware is ~250 MB.
SHARE_SKIP = re.compile(r"^(edk2-(aarch64|arm|riscv|loongarch64|i386).*|hppa-.*|.*\.dtb|openbios-.*|"
                        r"opensbi-.*|u-boot.*|s390-.*|slof\.bin|skiboot\.lid|npcm.*|QEMU,.*|"
                        r"palcode-.*|petalogix.*|pnv-.*|qboot\.rom|m68k-declrom)$")


def deps(path):
    out = subprocess.run(["otool", "-L", path], check=True, capture_output=True, text=True).stdout.splitlines()[1:]
    return [l.split()[0] for l in out if l.strip()]


def real_target(ref, loader):
    if ref.startswith("@loader_path/"):
        return os.path.realpath(os.path.join(os.path.dirname(loader), ref[len("@loader_path/"):]))
    if ref.startswith("@rpath/"):
        # our own prefixes build with rpaths into the prefix: look next to the loader and in its ../lib
        name = ref[len("@rpath/"):]
        for d in (os.path.dirname(loader), os.path.join(os.path.dirname(loader), "..", "lib")):
            p = os.path.join(d, name)
            if os.path.exists(p):
                return os.path.realpath(p)
        out = subprocess.run(["otool", "-l", loader], capture_output=True, text=True).stdout
        for rp in re.findall(r"path (\S+) \(offset", out):
            p = os.path.join(rp.replace("@loader_path", os.path.dirname(loader)), name)
            if os.path.exists(p):
                return os.path.realpath(p)
        sys.exit(f"bundle-engine: cannot resolve {ref} from {loader}")
    return os.path.realpath(ref)


def run(*a):
    subprocess.run(a, check=True, capture_output=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--prefix", required=True, help="QEMU install prefix (bin/, share/qemu/)")
    ap.add_argument("--angle", required=True, help="directory with ANGLE's libEGL.dylib and libGLESv2.dylib")
    ap.add_argument("--firmware", required=True, help="directory with OVMF_CODE-DEBUG.fd, OVMF_VARS-DEBUG.fd, README")
    ap.add_argument("--app", required=True)
    a = ap.parse_args()

    res = os.path.join(a.app, "Contents", "Resources")
    fw = os.path.join(a.app, "Contents", "Frameworks")
    qbin = os.path.join(res, "qemu", "bin")
    for d in (qbin, fw, os.path.join(res, "firmware")):
        os.makedirs(d, exist_ok=True)

    roots = []
    for b in ("qemu-system-x86_64", "qemu-img"):
        dst = os.path.join(qbin, b)
        shutil.copy2(os.path.join(a.prefix, "bin", b), dst)
        roots.append((dst, os.path.realpath(os.path.join(a.prefix, "bin", b))))
    for lib in ("libEGL.dylib", "libGLESv2.dylib"):
        dst = os.path.join(fw, lib)
        shutil.copy2(os.path.join(a.angle, lib), dst)
        roots.append((dst, os.path.realpath(os.path.join(a.angle, lib))))

    # walk the dependency graph from the original files; copy each non-system dylib once, by its file name
    copied = {}                      # original realpath -> bundled name
    todo = list(roots)
    while todo:
        dst, orig = todo.pop()
        for ref in deps(orig):
            if ref.startswith(SYSTEM) or os.path.basename(ref) == os.path.basename(orig):
                continue
            src = real_target(ref, orig)
            name = os.path.basename(ref)
            if src not in copied:
                copied[src] = name
                d = os.path.join(fw, name)
                shutil.copy2(src, d)
                os.chmod(d, 0o755)
                todo.append((d, src))

    # rewrite: every bundled file refers to its dylibs as @rpath/<name>
    def fix(path, orig, rpath):
        os.chmod(path, 0o755)
        if path.endswith(".dylib"):
            run("install_name_tool", "-id", "@rpath/" + os.path.basename(path), path)
        for ref in deps(orig):
            if ref.startswith(SYSTEM):
                continue
            new = "@rpath/" + os.path.basename(ref)
            if ref != new:
                run("install_name_tool", "-change", ref, new, path)
        out = subprocess.run(["otool", "-l", path], capture_output=True, text=True).stdout
        for rp in re.findall(r"path (\S+) \(offset", out):
            run("install_name_tool", "-delete_rpath", rp, path)
        run("install_name_tool", "-add_rpath", rpath, path)

    for dst, orig in roots:
        fix(dst, orig, "@executable_path/../../../Frameworks" if "/qemu/bin/" in dst else "@loader_path")
    for src, name in copied.items():
        fix(os.path.join(fw, name), src, "@loader_path")

    # data files
    sq = os.path.join(a.prefix, "share", "qemu")
    dq = os.path.join(res, "qemu", "share", "qemu")
    os.makedirs(dq, exist_ok=True)
    for n in sorted(os.listdir(sq)):
        if SHARE_SKIP.match(n):
            continue
        s, d = os.path.join(sq, n), os.path.join(dq, n)
        (shutil.copytree(s, d, dirs_exist_ok=True) if os.path.isdir(s) else shutil.copy2(s, d))
    for src, dst in (("OVMF_CODE-DEBUG.fd", "OVMF_CODE.fd"), ("OVMF_VARS-DEBUG.fd", "OVMF_VARS.fd")):
        shutil.copy2(os.path.join(a.firmware, src), os.path.join(res, "firmware", dst))
    for readme in ("README.md", "README"):
        if os.path.exists(os.path.join(a.firmware, readme)):
            shutil.copy2(os.path.join(a.firmware, readme), os.path.join(res, "firmware", "README.md"))
            break

    # nothing may still point outside the bundle
    bad = []
    for d, _, files in os.walk(os.path.join(a.app, "Contents")):
        for f in files:
            p = os.path.join(d, f)
            if f.endswith(".dylib") or os.access(p, os.X_OK) and "/qemu/bin/" in p:
                for ref in deps(p):
                    if not ref.startswith(SYSTEM + ("@rpath/", "@executable_path/", "@loader_path/")):
                        bad.append(f"{p}: {ref}")
    if bad:
        sys.exit("bundle-engine: references outside the bundle:\n  " + "\n  ".join(bad))
    print(f"bundle-engine: {len(roots)} binaries, {len(copied)} dylibs into {fw}")


if __name__ == "__main__":
    main()
