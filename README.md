<p align="center"><img src="product/assets/app-icon-1024.png" alt="VMqemu3d" width="160"></p>

# VMqemu3d

**Mac OS X 10.6.8 Snow Leopard on an Apple-silicon Mac, with 3D acceleration.** VMqemu3d is a Mac app that
runs Snow Leopard in a window. The virtual machine has an **ATI Radeon HD 5870**: Snow Leopard's own ATI driver
drives it, Quartz Extreme and OpenGL 2.1 work as on a real Mac Pro, and the card's drawing runs on your Mac's GPU
through Metal.

[Download](#download) · [using it](#using-vmqemu3d) · [what works](#what-works) · [how it works](#how-it-works) ·
[building](#building)

<p align="center"><img src="product/assets/pixmark-piano.gif" alt="Mavericks running GpuTest's PixMark Piano on the emulated Radeon HD 5870" width="560"></p>
<p align="center"><sub>GpuTest PixMark Piano in a Mavericks guest: 5540 points, against 879 on a real Radeon HD 5770 (1024x640, 30 s)</sub></p>

## In short

- **Snow Leopard as it shipped.** It boots straight from its own disk: no OpenCore, no Clover, no patched kernel.
  The firmware inside the app starts Mac OS X the way a Mac's EFI does.
- **3D on your GPU.** Mac OS X sees a Radeon HD 5870 and uses Apple's own ATI driver; its 3D work is translated to
  Metal. OpenGL games and Quartz Extreme run on the Mac's GPU, not in software.
- **One app, nothing else to install.** QEMU, its libraries, the firmware and the HD 5870's video BIOS (the Mac
  Edition ROM, as on a real Mac Pro) are inside VMqemu3d.app. No Homebrew, no command line.
- **Several machines.** Each has its own disk (a copy-on-write overlay on one shared Snow Leopard image), one or two
  processors with up to 8 cores each, memory and network settings. A machine can also start from an empty disk with a
  processors with up to 8 cores each, memory and network settings. A machine can also start from an empty disk with a
  Mac OS X Install DVD in its drive (see [installing from a DVD](#using-vmqemu3d)).
- **Shows the boot.** From power-on the window shows the firmware, boot.efi and the kernel's verbose console on the
  card, as a Mac's EFI shows them, until Mac OS X's ATI driver takes over.
- **Tells you what went wrong.** When the window stays black because the firmware found nothing to start, or Mac OS X
  stopped with a kernel panic, VMqemu3d says so in the machine's pane, with what to do.
- **At home on today's Mac.** With VMqemu3d Tools installed in Mac OS X: copy and paste text both ways, drop files
  onto the window, fetch files back to the Mac, and SSH in from Terminal.
- **Powers off like a Mac.** The window's close button is the machine's power button: Mac OS X asks to shut down
  and turns itself off cleanly.

<p align="center"><img src="product/assets/screenshot-app.png" alt="VMqemu3d's window: a machine's settings" width="700"></p>

## Download

`VMqemu3d-<version>.zip` on the [Releases](../../releases) page holds VMqemu3d.app. You need:

- A Mac with Apple silicon and macOS 15 or later (each release's notes name its minimum: the app needs the macOS its
  bundled libraries were built for).
- A **never-booted Mac OS X 10.6.8 image** from the Internet Archive, either edition:
  - Mac OS X 10.6.8: `Snow_Leopard_10.6.8.dmg`
    ([download](https://archive.org/download/snow-leopard-10.6.8/Snow_Leopard_10.6.8.dmg),
    [item page](https://archive.org/details/snow-leopard-10.6.8)); the first start opens Setup Assistant.
  - Mac OS X Server 10.6.8 ([item page](https://archive.org/details/snow-leopard-server-10.6.8)); the first start opens
    Server Assistant. Of the 10.6 editions, only Server's license allows virtualization (see [license](#license)).

  Both are accelerated from the first boot screen and are the quickest way to a working machine: nothing to install,
  no update to run. Choose one in VMqemu3d, drop it on the window or the Dock icon, or open it with VMqemu3d from the
  Finder: VMqemu3d converts it to its own disk format itself; a `.qcow2` of the same image works too. VMqemu3d does not include or download Mac OS X; the one piece of Apple-made code in
  the app is the EFI driver inside the HD 5870 Mac Edition video BIOS (see [license](#license)).
- Your Mac's **SMC key** (64 characters). Mac OS X checks it at boot; Apple-silicon Macs have no SMC to read it
  from, so VMqemu3d asks for it once and keeps it in your Keychain.

Unzip it and move VMqemu3d.app to Applications. It is signed ad hoc, not notarized, so macOS refuses to open it the
first time: open System Settings > Privacy & Security and click Open Anyway, or run
`xattr -dr com.apple.quarantine /Applications/VMqemu3d.app`.

## Using VMqemu3d

1. **Choose the Snow Leopard image, or drop it on the window or the Dock icon.** VMqemu3d looks inside first: the
   10.6.8 image is converted once into its own read-only base disk (`Images/SnowLeopard-10.6.8.qcow2`, the original
   stays as it is) and the first machine is made on it, ready to start; anything that is neither a Mac OS X 10.6
   system nor an Install DVD is refused with the reason. Once machines are built on the base, VMqemu3d will not
   replace it.
2. **More machines: New Machine.** Each is a small disk of its own on top of the base. Pick the processors (1 or 2) and cores per processor (1 to 8, up to this Mac's cores), memory
   (2 to 16 GB) and network (shared with this Mac, or none). SSH from this Mac forwards a port on 127.0.0.1 to the
   machine, and VMqemu3d shows the `ssh` command.
3. **Start.** The first start asks for the SMC key. A new machine opens in Setup Assistant; create your account.
4. **Install VMqemu3d Tools.** The VMqemu3d Tools disk is on Mac OS X's desktop: double-click
   *Install VMqemu3d Tools* and enter your password once. Then:
   - text you copy on one side pastes on the other;
   - files dropped onto the machine's window arrive on Mac OS X's Desktop;
   - Machine > Get File from Guest copies a Mac OS X file to a folder on your Mac;
   - Remote Login is on, so the `ssh` command VMqemu3d shows works.
5. **Shut down** with the window's close button or *Shut Down…* in VMqemu3d: Mac OS X shows its shut-down dialog,
   as Apple menu > Shut Down does. Before anyone has logged in, Mac OS X sleeps instead and VMqemu3d ends the
   machine then. *Force Stop* is there when Mac OS X does not answer.

<details>
<summary><b>Where machines live, and managing them</b></summary>

Machines live in `~/Library/Application Support/VMqemu3d/` (Show Files opens a machine's folder). Settings change
while the machine is off. Start, Shut Down, Show Files and Move to Trash are in the toolbar and in a machine's
right-click menu; Delete or File > Move to Trash (⌘⌫) asks before it moves a machine (its disk, NVRAM and settings)
to the Trash.

</details>

<details>
<summary><b>Startup: verbose boot and boot arguments</b></summary>

*Verbose boot* switches Mac OS X between its startup messages and the grey Apple screen; *Boot
arguments* edits the rest (for example `-x` for safe mode). Both are kept in the machine's NVRAM and change while it is
off; VMqemu3d keeps a copy of the previous NVRAM next to it (`vars.fd.bak`).

</details>

<details>
<summary><b>Installing from a DVD</b></summary>

New Machine > *Install from a DVD…* (or drop a Mac OS X 10.6 Install DVD image on the
window) makes a machine with an empty disk (32 to 256 GB, using space only as it fills) and the DVD in its drive; each
machine also has *Insert Install DVD…* and *Eject*. A `.dmg` is converted once into VMqemu3d's folder; `.iso` and
`.cdr` images are read where they are. The empty disk comes first in the boot order, so the machine starts the DVD
until Mac OS X is installed on the disk.

<details>
<summary><b>Installing from a disc older than 10.6.4 (10.6.0, 10.6.3 Server): no acceleration until 10.6.8</b></summary>

<br>

A Mac OS X 10.6 Install DVD (10.6.0, the retail disc or Apple's developer download) and the Mac OS X Server 10.6.3
install disc both install, but neither the installer nor the installed system is accelerated: no Quartz Extreme, no
OpenGL, and a mouse pointer that moves in jerks. Neither has a driver for the Radeon HD 5000 series; Apple's
ATI5000Controller and ATIRadeonX3000 came with the 2010 Macs (10.6.4), so these systems show only the plain
framebuffer the firmware set up and draw the pointer in software. The Server disc has only an Apple Partition Map;
the firmware reads it since VMqemu3d 0.1.4.

The drivers arrive with the 10.6.8 update. Software Update in Mac OS X offers it: on a 10.6.0 install it went
straight to 10.6.8, and after the restart System Profiler shows the card as "ATI Radeon HD 5870" with its ROM and
EFI driver, driving the display, as on a real Mac Pro, and the Flurry screen saver (OpenGL) runs. The start in between (the update installed, not yet
restarted into 10.6.8) logs link errors for ATI5000Controller; they are gone once 10.6.8 runs.

If Software Update does not offer it: download **Mac OS X 10.6.8 Update Combo v1.1** (Server: **Mac OS X Server
10.6.8 Update Combo**) from Apple's support downloads (the combo, not the delta: it updates from any 10.6 version),
drop it on the machine's window to copy it into Mac OS X (VMqemu3d Tools), run it and restart.

</details>

<details>
<summary><b>Installing from the Mac Pro 2010 10.6.4 restore DVD</b></summary>

<br>

The 10.6.4 restore DVD carries the HD 5000 drivers, so it is accelerated from its installer on: the installer screens
run on the card's driver at 1920x1080, unlike the older discs above; a whole
install from it has not been run yet (see the known limits below). It needs the Mac Edition video BIOS (the app's
default): the DVD's display driver takes the card's properties from the BIOS's EFI driver.

</details>

</details>

<details>
<summary><b>Graphics card: the video BIOS, or a ROM of your own</b></summary>

The emulated Radeon HD 5870 gets the Mac Edition video BIOS, which the app includes. Its EFI
driver draws the startup screens on the card and publishes the properties the 10.6.4 DVD's display driver needs.
*Choose ROM…* gives one machine a ROM of your own instead (it is copied into the machine; an ATI/AMD PCI option ROM is
required), *Use Built-in* goes back.

</details>

## What works

- Mac OS X 10.6.8 boots to the desktop with Apple's own CPU power management (AppleIntelCPUPowerManagement). Booted
  without a panic: 1 processor with 1, 2, 4 or 8 cores, and 2 processors with 1, 2, 4 or 6 cores each (the larger
  layouts three times each in the firmware's tests). 1 processor with 6 cores is offered but has not been booted yet.
- The HD 5870 runs Apple's ATI5000Controller and ATIRadeonX3000 drivers: the ATI framebuffer, Quartz Extreme and
  OpenGL 2.1 ("ATI Radeon HD 5870 OpenGL Engine"). The project's OpenGL feature suite passes 88 of 88 cases.
- glmark2 for Mac OS X runs its scenes on the card, for example terrain at about 300 frames per second and
  jellyfish at about 2200–2500 on an M4 Pro.
- Sound plays through your Mac's speakers with Mac OS X's own AppleHDA driver, nothing installed in the guest:
  the machine has an Intel HD Audio controller and an emulated Realtek ALC885, the codec of a Mac Pro.

<details>
<summary><b>Known limits</b></summary>

One display; sound is output only (no microphone or line-in yet); files move by drag-and-drop and Get File, not through
a shared folder; explicit-gradient texture LOD is approximated for speed. The
project's other OpenGL test failures fail the same way on a real Mac Pro: they are the 10.6 driver's.
Installing from a DVD is new: a 10.6.0 DVD installs to the desktop, without the card's driver until Software Update brings it to 10.6.8 (above);
the Mac Pro 2010 10.6.4 restore DVD shows its installer on the card, but no install from it has been run to the end
yet. The never-booted 10.6.8 image is the tested way to a working machine.

</details>

## How it works

<details>
<summary><b>The machine: QEMU with an emulated Radeon HD 5870 drawing through Metal</b></summary>

The machine is QEMU 10.0.12 (UTM's tree) with this project's patches: an emulated **ATI Radeon HD 5870**
(Evergreen, PCI 1002:6898) whose command processor decodes the driver's PM4 command streams and draws them with
Metal, its shaders translated from the Evergreen ISA to Metal Shading Language; the card has the real one's
64-bit BARs and answers what the Mac Edition ROM's EFI driver and the 10.6.4 driver's PowerPlay wait for (a 27 MHz
counter, vertical blank, the SMC's SRAM and messages); a simple boot framebuffer (ramfb) stands in when the card
has no Mac ROM; TCG fixes Snow Leopard needs
(MONITOR/MWAIT idling, full-precision x87 loads); and window fixes (Retina scaling, the close
button as the power button).

</details>

<details>
<summary><b>The firmware: AppleOvmfPkg, Mac OS X booting directly</b></summary>

The firmware is AppleOvmfPkg: OVMF with HFS+, Apple's boot policy and the Mac identity (a Mac Pro 5,1) built
in, so Mac OS X boots directly. It runs the video BIOS's EFI driver (EFI Byte Code, UGA) behind a GOP, and keeps
Apple's device-property database, which carries the card's ATY,* properties to Mac OS X. QEMU's `isa-applesmc`
stands in for the SMC.

</details>

<details>
<summary><b>The display: ANGLE in QEMU's Cocoa window</b></summary>

The display reaches the Mac through ANGLE (OpenGL ES on Metal) in QEMU's Cocoa window.

</details>

<details>
<summary><b>Sound: an emulated Realtek ALC885 for Apple's AppleHDA</b></summary>

Mac OS X 10.6's AppleHDA only plays through codecs it has a class for; QEMU's generic HD Audio codecs get a
device with no output formats. The machine therefore has `hda-alc885`, a QEMU model of the Realtek ALC885/ALC889A
in Mac Pros (its widget graph taken from an Apple ALC889A, its jack settings from AppleHDA's own Mac
configuration), on an ICH9 HD Audio controller that the DSDT names `HDEF` and that reports `layout-id` 12, as a
Mac Pro's firmware does. AppleHDA then uses its stock Mac Pro layout. Output goes to macOS through CoreAudio.
QEMU patch 0059.

</details>

<details>
<summary><b>VMqemu3d Tools: clipboard and files over a CPUID channel</b></summary>

VMqemu3d Tools is a small agent in Mac OS X (from [Ptolemy](https://github.com/dadanobel/ptolemy)'s Tools
agent) that talks to QEMU through a CPUID channel: clipboard and file transfer, no network needed.

</details>

## Building

Releases are built by GitHub Actions; the same steps build VMqemu3d on your own Mac.

<details>
<summary><b>Building from source</b></summary>

Clone with `git clone --recurse-submodules` to get the firmware's source too (`firmware/AppleOvmfPkg`); the build itself
uses the committed firmware files and does not need it. On an Apple-silicon Mac with Xcode, Python 3 and Homebrew
(`brew install meson ninja pkg-config glib pixman libslirp capstone libusb libssh libgcrypt`):

```sh
# UTM's QEMU 10.0.12 and its patch
mkdir -p src/UTM-5.0.8/patches
curl -L -o src/qemu-10.0.12-utm.tar.xz \
  https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/qemu-10.0.12-utm.tar.xz
curl -L -o src/UTM-5.0.8/patches/qemu-10.0.12-utm.patch \
  https://raw.githubusercontent.com/utmapp/UTM/v5.0.8/patches/qemu-10.0.12-utm.patch

scripts/build-angle.sh                                   # ANGLE (Metal)          -> prefix-angle/
ANGLE_INC=$PWD/prefix-angle/include scripts/build-epoxy.sh   # libepoxy        -> prefix/
scripts/build-virgl.sh                                   # virglrenderer          -> prefix/
scripts/prepare-qemu.sh                                  # UTM's QEMU + patches/series -> src/qemu-10.0.12-utm
QEMU_PREFIX=$PWD/prefix-qemu scripts/build-qemu.sh       # QEMU                   -> prefix-qemu/
scripts/build-tools.sh                                   # the Tools disk         -> build/VMqemu3d-Tools.img
VGABIOS_MAC=Apple.HD5870.1024.100630.rom \
QEMU_PREFIX=prefix-qemu ANGLE_LIB=prefix-angle/lib VERSION=0.1.0 scripts/build-product.sh --zip
                                                         # -> build/VMqemu3d.app, build/VMqemu3d-0.1.0.zip
```

`VGABIOS_MAC` is the HD 5870 Mac Edition ROM that releases bundle (`Apple.HD5870.1024.100630.rom`, md5
`5f0fafe9963e3da4a5ba023b07e7c134`); the file itself is kept out of the repository.

`scripts/bundle-engine.py` copies QEMU and every library it loads into the app and relinks them; the build stops if
anything still points outside the bundle. The app's minimum macOS is set from what its libraries were built for.

</details>

<details>
<summary><b>Releases (GitHub Actions)</b></summary>

Actions > Release > Run workflow, with a version number. The workflow
(`.github/workflows/release.yml`) builds everything above on macOS 15 and publishes the zip as a release. Its
*runner* choice is `self-hosted` (default: a Tart macOS 15 VM registered as a runner with the label `vmq3d`, so the
build uses no GitHub minutes) or `github` (GitHub's `macos-15`). The Mac Edition ROM comes from three repository
secrets, `VGABIOS_MAC_1`..`3` (the ROM gzipped, base64, split because a secret holds at most 48 KB); the build stops
if they are missing or the md5 differs.

</details>

<details>
<summary><b>Repository layout</b></summary>

| Path | What |
|---|---|
| `product/` | VMqemu3d.app (SwiftUI), the Tools installer and guest agent build, icon and screenshots |
| `patches/`, `patches/series` | the QEMU patch set over UTM's QEMU 10.0.12 |
| `firmware/` | the AppleOvmfPkg firmware the app boots with (see its README); its source is the `firmware/AppleOvmfPkg` submodule |
| `scripts/` | building ANGLE, libepoxy, virglrenderer, QEMU, the Tools disk and the app |
| `guest/agent/` | the source of the Tools agent (`product/tools/pt-agent` is its build for Mac OS X 10.6) |

</details>

## Credits

<details>
<summary><b>Projects VMqemu3d builds on</b></summary>

- [QEMU](https://www.qemu.org), as [UTM](https://github.com/utmapp/UTM)'s QEMU 10.0.12 tree and UTM 5.0.8's patch,
  with this repository's patches on top (`patches/series`, `scripts/prepare-qemu.sh`).
- [Ptolemy](https://github.com/dadanobel/ptolemy): VMqemu3d Tools is a port of its Tools agent (`guest/agent/`,
  patch 0018). Its Optics draw library (`src/optics`, commit `fd196a0`) was the draw decoder and Metal executor of
  the X1600 reference device used during development (patch 0007; not part of the app), and its handling of guest
  memory that the GPU owns informed the HD 5870's Metal path.
- [AppleOvmfPkg](https://github.com/startergo/AppleOvmfPkg), built on edk2's OVMF and OpenCorePkg: the firmware
  (`firmware/`).
- ANGLE (the display, OpenGL ES on Metal), libepoxy and virglrenderer, built by the release workflow and bundled.
- Register meanings for the emulated Radeons: Mesa (`r300_reg.h`, the r300/r600/evergreen drivers), Linux
  `radeon_reg.h`, and AMD's R3xx register reference and Evergreen ISA, cited where they are used.
- The sound codec's widget graph comes from an Apple ALC889A dump in
  [hda-emu](https://github.com/cmatsuoka/hda-emu)'s codec collection (`codecs/alc889a-macbook-pro-41`, patch 0059).
- Libraries bundled with the engine, from Homebrew: GLib, pixman, libslirp, libusb, libssh, OpenSSL, libgcrypt and
  libgpg-error, Capstone, gettext's libintl and PCRE2.

</details>

## License

GPL-2.0-or-later, as QEMU: see [LICENSE](LICENSE). The firmware is edk2/OpenCorePkg code (BSD). The HD 5870 PC video
BIOS in patch 0051 is AMD's. The HD 5870 Mac Edition video BIOS that release builds bundle is AMD's and Apple's (its
EFI driver); it is not part of this repository. The app icon is made from a photograph of snow leopard cubs. Mac OS X and Snow Leopard are trademarks of Apple Inc.; VMqemu3d is not affiliated
with Apple or AMD.

**Mac OS X's own license.** macOS itself is licensed by Apple's software license agreement, which allows it only on
Apple-branded computers: from OS X Lion on, up to two additional virtual instances on a Mac you own or control that
already runs macOS; for Mac OS X 10.6, only the Server edition allows virtualization (one license per copy, on
Apple-branded hardware). Run macOS guests on a Mac, and check the agreement of the version you use. This is not legal
advice.
