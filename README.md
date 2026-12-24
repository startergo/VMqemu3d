<p align="center"><img src="product/assets/app-icon-1024.png" alt="VMqemu3d" width="160"></p>

# VMqemu3d

**Classic Mac OS X on an Apple-silicon Mac, with 3D acceleration.** VMqemu3d is a Mac app that runs Mac OS X in a
window. The virtual machine has an **ATI Radeon HD 5870**: Mac OS X's own ATI driver drives it, and the card's
drawing runs on your Mac's GPU through Metal.

- **Mac OS X 10.6.8 Snow Leopard**: Quartz Extreme and OpenGL 2.1, as on a real Mac Pro.
- **OS X 10.9 Mavericks**: OpenGL 4.1 core profile with geometry and tessellation shaders, from Apple's own
  AMDRadeonX3000 driver.

[Download](#download) · [which Mac OS X](#which-mac-os-x) · [using it](#using-vmqemu3d) ·
[what works](#what-works) · [how it works](#how-it-works) · [building](#building)

<p align="center"><img src="product/assets/pixmark-piano.gif" alt="Mavericks running GpuTest's PixMark Piano on the emulated Radeon HD 5870" width="560"></p>
<p align="center"><sub>GpuTest PixMark Piano in a Mavericks guest: 5540 points in 30 s, against 879 on a real Radeon HD 5770
(1024x640, with the hybrid x86 engine; see <a href="#performance">performance</a>)</sub></p>

## In short

- **Mac OS X as it shipped.** It boots straight from its own disk: no OpenCore, no Clover, no patched kernel. The
  firmware inside the app starts Mac OS X the way a Mac's EFI does.
- **3D on your GPU.** Mac OS X sees a Radeon HD 5870 and uses Apple's own ATI driver; its command streams and
  shaders are translated to Metal. OpenGL games, benchmarks and Quartz Extreme run on the Mac's GPU, not in software.
- **Fast where it counts.** Mac OS X's own code runs through a hybrid x86 engine on Hypervisor.framework, and the
  card's drawing on the Mac's GPU: the heavy GpuTest scenes run two to six times faster than on a real Radeon HD 5770.
- **One app, nothing else to install.** QEMU, its libraries, the firmware and the HD 5870's video BIOS (the Mac
  Edition ROM, as on a real Mac Pro) are inside VMqemu3d.app. No Homebrew, no command line.
- **Machines from a Snow Leopard image, an Install DVD or Apple's Internet Recovery.** Each machine has its own
  disk, one or two processors with up to 8 cores each, memory and network settings.
- **Shows the boot and tells you what went wrong.** The window shows the firmware, boot.efi and the kernel's verbose
  console on the card until Mac OS X's driver takes over; a black window because nothing could start, or a kernel
  panic, is reported in the machine's pane with what to do.
- **At home on today's Mac.** With VMqemu3d Tools installed in Mac OS X: copy and paste text both ways, drop files
  onto the window, fetch files back to the Mac, and SSH in from Terminal. Sound plays through your Mac's speakers.
- **Powers off like a Mac.** The window's close button is the machine's power button: Mac OS X asks to shut down
  and turns itself off cleanly.

<p align="center"><img src="product/assets/screenshot-app.png" alt="VMqemu3d's window: a machine's settings" width="700"></p>

## Download

`VMqemu3d-<version>.zip` on the [Releases](../../releases) page holds VMqemu3d.app. Unzip it and move VMqemu3d.app
to Applications. It is signed ad hoc, not notarized, so macOS refuses to open it the first time: open System
Settings > Privacy & Security and click Open Anyway, or run `xattr -dr com.apple.quarantine /Applications/VMqemu3d.app`.

You need:

- A Mac with Apple silicon and macOS 15 or later (each release's notes name its minimum).
- Your Mac's **SMC key** (64 characters). Mac OS X checks it at boot; Apple-silicon Macs have no SMC to read it
  from, so VMqemu3d asks for it once and keeps it in your Keychain.
- A Mac OS X to run (VMqemu3d does not include Mac OS X; see [which Mac OS X](#which-mac-os-x)).

## Which Mac OS X

| Mac OS X | How to get it into VMqemu3d | 3D | State |
|---|---|---|---|
| **10.6.8 Snow Leopard** (and Server) | the never-booted 10.6.8 image from the Internet Archive; or an Install DVD | OpenGL 2.1, Quartz Extreme | tested way to a working machine |
| **10.9.5 Mavericks** | *New Machine > From macOS Recovery…* (downloaded from Apple) | OpenGL 4.1 core | installs and runs accelerated |
| 10.7 Lion | Internet Recovery | — | Recovery boots; not installed yet |
| 10.8 Mountain Lion | Internet Recovery | — | Recovery boots; Apple's server refuses its installer for this machine |
| 10.10 Yosemite | Internet Recovery | — | Recovery boots; its installer asks for an Apple ID; not installed yet |
| 10.11 – 12 Monterey | Internet Recovery | — | Apple serves the recovery; not booted yet |

<details>
<summary><b>The Snow Leopard images</b></summary>

A **never-booted Mac OS X 10.6.8 image** from the Internet Archive, either edition:

- Mac OS X 10.6.8: `Snow_Leopard_10.6.8.dmg`
  ([download](https://archive.org/download/snow-leopard-10.6.8/Snow_Leopard_10.6.8.dmg),
  [item page](https://archive.org/details/snow-leopard-10.6.8)); the first start opens Setup Assistant.
- Mac OS X Server 10.6.8 ([item page](https://archive.org/details/snow-leopard-server-10.6.8)); the first start opens
  Server Assistant. Of the 10.6 editions, only Server's license allows virtualization (see [license](#license)).

Both are accelerated from the first boot screen and are the quickest way to a working machine: nothing to install,
no update to run. VMqemu3d converts the image to its own disk format itself; a `.qcow2` of the same image works too.

</details>

<details>
<summary><b>Mavericks and later: Internet Recovery</b></summary>

*New Machine > From macOS Recovery…* lists 10.7 Lion to 12 Monterey. VMqemu3d asks Apple's recovery server for the
release's recovery image (the method of OpenCore's `macrecovery`), checks its chunklist against Apple's signature
and every chunk's hash, and makes a machine with an empty disk and the recovery attached. Mac OS X's own installer
then downloads the full system from Apple.

Mavericks' installer checks that the Mac is eligible before it downloads. The machine itself is a Mac Pro 5,1 with
no serial of its own, so for 10.9 the sheet offers Mavericks Forever's identity (donated by dosdude1) or a folder of
identifiers from a Mac you own; it is used only while the recovery is attached, and *Eject* removes it.

macOS 10.14 Mojave and later have no driver for the HD 5000 series; they would need it restored, as dosdude1's
patchers and OpenCore Legacy Patcher do on real Mac Pros. That is not done yet.

</details>

## Using VMqemu3d

1. **Make a machine.** Drop the Snow Leopard 10.6.8 image on the window or the Dock icon, or choose it: it is
   converted once into a read-only base disk (`Images/SnowLeopard-10.6.8.qcow2`; the original stays as it is) and the
   first machine is made on it, ready to start. More machines: *New Machine*, from that image, from an Install DVD, or
   *From macOS Recovery…*. Pick the processors (1 or 2), cores per processor (1 to 8, up to this Mac's cores), memory
   (2 to 16 GB) and network (shared with this Mac, or none).
2. **Start.** The first start asks for the SMC key. A machine on the 10.6.8 image opens in Setup Assistant; a machine
   from Recovery or a DVD opens the installer.
3. **Install VMqemu3d Tools.** The VMqemu3d Tools disk is on Mac OS X's desktop: double-click
   *Install VMqemu3d Tools* and enter your password once. Then text you copy on one side pastes on the other, files
   dropped onto the window arrive on Mac OS X's Desktop, *Machine > Get File from Guest* copies a file back, and Remote
   Login is on, so the `ssh` command VMqemu3d shows (a port on 127.0.0.1 forwarded to the machine) works. On OS X
   10.9 and later it also installs *Wine Mavericks* in Applications
   ([Wine 11.23 built for 10.9](https://github.com/startergo/wine-mavericks), with a double-click front end for Windows
   programs and bottles), and lets the video decode framework consider the HD 5870 (AppleGVA `allowSingleGPU`). On
   10.9 it also decodes H.264 on the Mac: VMqemu3d's decoder plugin takes the place of Apple's AMD one (kept beside
   it) and hands each frame to the Mac's VideoToolbox, so QuickTime Player and other VideoDecodeAcceleration /
   VideoToolbox users get hardware-speed decoding.
   On 10.9.5 it also corrects a fault in Apple's Radeon GL driver that stops some 3D programs (real Radeon cards have
   it too); *Uninstall VMqemu3d Tools* puts Apple's driver back.
4. **Shut down** with the window's close button or *Shut Down…*: Mac OS X shows its shut-down dialog, as Apple menu >
   Shut Down does. Before anyone has logged in, Mac OS X sleeps instead and VMqemu3d ends the machine then. *Force
   Stop* is there when Mac OS X does not answer.

<details>
<summary><b>Where machines live, and managing them</b></summary>

Machines live in `~/Library/Application Support/VMqemu3d/` (Show Files opens a machine's folder). Settings change
while the machine is off. Start, Shut Down, Show Files and Move to Trash are in the toolbar and in a machine's
right-click menu; Delete or File > Move to Trash (⌘⌫) asks before it moves a machine (its disk, NVRAM and settings)
to the Trash. Each machine on the 10.6.8 image is a copy-on-write overlay on the shared base disk.

</details>

<details>
<summary><b>Startup: verbose boot and boot arguments</b></summary>

*Verbose boot* switches Mac OS X between its startup messages and the grey Apple screen; *Boot arguments* edits the
rest (for example `-x` for safe mode). Both are kept in the machine's NVRAM and change while it is off; VMqemu3d keeps
a copy of the previous NVRAM next to it (`vars.fd.bak`).

</details>

<details>
<summary><b>Installing Snow Leopard from a DVD</b></summary>

New Machine > *Install from a DVD…* (or drop a Mac OS X 10.6 Install DVD image on the window) makes a machine with an
empty disk (32 to 256 GB, using space only as it fills) and the DVD in its drive; each machine also has *Insert
Install DVD…* and *Eject*. A `.dmg` is converted once into VMqemu3d's folder; `.iso` and `.cdr` images are read where
they are. The empty disk comes first in the boot order, so the machine starts the DVD until Mac OS X is installed.

**Discs older than 10.6.4 (10.6.0, 10.6.3 Server)** install, but neither the installer nor the installed system is
accelerated: they have no driver for the Radeon HD 5000 series (Apple's ATI5000Controller and ATIRadeonX3000 came with
the 2010 Macs, 10.6.4), so they show the plain framebuffer the firmware set up and draw the pointer in software. The
drivers arrive with the 10.6.8 update: Software Update offers it (on a 10.6.0 install it went straight to 10.6.8), or
drop **Mac OS X 10.6.8 Update Combo v1.1** (Server: **Mac OS X Server 10.6.8 Update Combo**) from Apple's support
downloads on the window, run it and restart. The Server disc has only an Apple Partition Map; the firmware reads it.

**The Mac Pro 2010 10.6.4 restore DVD** carries the HD 5000 drivers, so its installer runs on the card's driver at
1920x1080. It needs the Mac Edition video BIOS (the default): its display driver takes the card's properties from the
BIOS's EFI driver. A whole install from it has not been run yet.

</details>

<details>
<summary><b>Graphics card: the video BIOS, or a ROM of your own</b></summary>

The emulated Radeon HD 5870 gets the Mac Edition video BIOS, which the app includes. Its EFI driver draws the startup
screens on the card and publishes the properties Mac OS X's display drivers read. *Choose ROM…* gives one machine a ROM
of your own instead (it is copied into the machine; an ATI/AMD PCI option ROM is required), *Use Built-in* goes back.

</details>

## What works

<details open>
<summary><b>Snow Leopard 10.6.8</b></summary>

<p align="center"><img src="product/assets/snow-leopard-boot.gif" alt="A never-booted Snow Leopard 10.6.8 machine starting: firmware, kernel, the ATI driver taking over, the welcome movie and Setup Assistant" width="560"></p>
<p align="center"><sub>A new machine on the never-booted 10.6.8 image, from power-on to Setup Assistant: the firmware, the
kernel's console, Apple's ATI driver taking the display, then the welcome movie on the card (about 117 s, shown about
6× faster)</sub></p>

- Boots to the desktop with Apple's own CPU power management (AppleIntelCPUPowerManagement), with 1 processor of 1,
  2, 4 or 8 cores or 2 processors of 1, 2, 4 or 6 cores each.
- The HD 5870 runs Apple's ATI5000Controller and ATIRadeonX3000 drivers: the ATI framebuffer, Quartz Extreme and
  OpenGL 2.1 ("ATI Radeon HD 5870 OpenGL Engine"). The project's OpenGL feature suite passes all its cases; in
  piglit's 2012 suite the emulated card passes 97.9 % of the cases (5134 of 5242), and most of the rest fail the same
  way on a real Mac Pro: they are the 10.6 driver's.
- glmark2 runs its scenes on the card, for example terrain at about 300 frames per second and jellyfish at about
  2200–2500 on an M4 Pro.

</details>

<details open>
<summary><b>Mavericks 10.9.5</b></summary>

- Installs from Apple's Internet Recovery through the app and starts Apple's AMDRadeonX3000 driver: OpenGL 4.1 core
  profile ("ATI Radeon HD 5870 OpenGL Engine", "4.1 ATI-1.24.39").
- Geometry shaders, tessellation (hull and domain shaders, run as Metal passes), transform feedback, instancing,
  dual-source blending and layered rendering. Of current piglit's OpenGL 4.1 core lists, the rows that pass on a real
  Radeon HD 5770 under Mavericks are compared row by row; the tessellation rows that pass on the real card pass here.
- GpuTest 0.7.0 runs all ten of its scenes with pictures matching the real card's (FurMark, TessMark x8 to x64,
  PixMark Piano and Volplosion, GiMark, Plot3D, triangle).

</details>

<details>
<summary><b>Sound, USB, sleep</b></summary>

- Sound plays through your Mac's speakers with Mac OS X's own AppleHDA driver, nothing installed in the guest: the
  machine has an Intel HD Audio controller and an emulated Realtek ALC885, the codec of a Mac Pro.
- USB is presented as the Mac Pro 5,1's ICH10 controllers, keyboard and tablet on one of them.
- Sleep and wake (ACPI S3) with keyboard and pointer kept, tested on Mavericks and the Lion and Mavericks Recovery
  systems, on machines with 2 or more CPUs (new machines have 2 processors of 2 cores).

</details>

<details>
<summary><b>Known limits</b></summary>

- One display; sound is output only; files move by drag-and-drop and Get File, not through a shared folder.
- With a single CPU, the Recovery systems' Ethernet driver (10.7 to 10.9) can lock up after a wake (no input, or no
  picture); give the machine 2 or more CPUs. Once on Mavericks the disk did not resume from sleep; if that happens,
  turn sleep off in Mac OS X (`sudo pmset -a sleep 0`).
- macOS 10.14 and later: no HD 5000 driver yet (see [which Mac OS X](#which-mac-os-x)).
- The first GpuTest run after a boot is sometimes much slower for its whole 30 s; later runs are normal. Not explained
  yet.

</details>

### Performance

<details open>
<summary><b>GpuTest 0.7.0 on Mavericks: emulated HD 5870 against a real Radeon HD 5770</b></summary>

<br>

Each scene runs 30 s at 1024x640; the score is the number of frames drawn. The real card is a Radeon HD 5770 in a
Mac Pro 5,1 under Mavericks 10.9.5. The emulated HD 5870 runs on an M4 Pro with the hybrid x86 engine (below, on by
default), Mavericks with 2 processors of 4 cores. Pictures match the real card's in every scene.

| Scene | Real HD 5770 | Emulated HD 5870 | |
|---|---:|---:|---:|
| PixMark Piano | 879 | 5540 | 6.3× |
| FurMark | 1258 | 3895 | 3.1× |
| GiMark | 755 | 1798 | 2.4× |
| TessMark x64 | 522 | 1216 | 2.3× |
| TessMark x32 | 1897 | 4165 | 2.2× |
| Volplosion | 1452 | 3177 | 2.2× |
| TessMark x16 | 6091 | 12509 | 2.1× |
| Plot3D | 7243 | 14436 | 2.0× |
| TessMark x8 | 14621 | 26078 | 1.8× |
| triangle | 72124 | 51142 – 62722 | 0.7 – 0.9× |

The heavy shader scenes are bound by the Mac's GPU and run well ahead of the real card. The triangle scene draws a
few thousand frames a second and is bound by the per-frame work of the guest and the emulated command processor.
With the engine switched off, CPU-bound scenes are slower: measured before the latest command-processor changes,
triangle about 10000 under TCG against about 20000 with the engine.

</details>

## How it works

<details>
<summary><b>The machine: QEMU with an emulated Radeon HD 5870 drawing through Metal</b></summary>

The machine is QEMU 10.0.12 (UTM's tree) with this project's patches: an emulated **ATI Radeon HD 5870**
(Evergreen, PCI 1002:6898) whose command processor decodes the driver's PM4 command streams and draws them with
Metal. Its shaders are translated from the Evergreen ISA to Metal Shading Language: vertex, pixel, geometry and the
tessellation stages, which run as extra Metal passes. The card has the
real one's 64-bit BARs and answers what the Mac Edition ROM's EFI driver and the drivers' PowerPlay wait for (a
27 MHz counter, vertical blank, the SMC's SRAM and messages). Fences are written when Metal finishes the work, so the
driver never waits on the GPU in the command processor's thread. A simple boot framebuffer (ramfb) stands in when the
card has no Mac ROM; TCG fixes Mac OS X needs (MONITOR/MWAIT idling, full-precision x87 loads); window fixes (Retina
scaling, the close button as the power button).

</details>

<details>
<summary><b>The hybrid x86 engine</b></summary>

QEMU's TCG translates every guest instruction. The hybrid engine from
[VirtualIntelMacOnAppleSilicon](https://github.com/startergo/VirtualIntelMacOnAppleSilicon) (HybridHypervisor, MIT)
runs the guest's x86 code through Hypervisor.framework with its own binary translator, and hands device accesses back
to QEMU (patch 0084). The HD 5870's VRAM is mapped into the engine directly; the engine logs the guest's stores to it
by write faults so the card still sees them (patch 0087, `patches/hybrid-engine/`). It roughly doubles CPU-bound
scenes. Releases carry it and every machine uses it by default; a machine's *Speed > Hybrid x86 engine* switch turns
it off (QEMU's translator alone), for example to tell whether a problem comes from the engine.

</details>

<details>
<summary><b>The firmware: AppleOvmfPkg, Mac OS X booting directly</b></summary>

The firmware is AppleOvmfPkg: OVMF with HFS+, Apple's boot policy and the Mac identity (a Mac Pro 5,1) built in, so
Mac OS X boots directly. It runs the video BIOS's EFI driver (EFI Byte Code, UGA) behind a GOP, and keeps Apple's
device-property database, which carries the card's ATY,* properties to Mac OS X. QEMU's `isa-applesmc` stands in for
the SMC. For Internet Recovery the app can give it identifiers through `fw_cfg` while the recovery is attached.

</details>

<details>
<summary><b>The display: ANGLE in QEMU's Cocoa window</b></summary>

The display reaches the Mac through ANGLE (OpenGL ES on Metal) in QEMU's Cocoa window.

</details>

<details>
<summary><b>Sound: an emulated Realtek ALC885 for Apple's AppleHDA</b></summary>

Mac OS X's AppleHDA only plays through codecs it has a class for; QEMU's generic HD Audio codecs get a device with no
output formats. The machine therefore has `hda-alc885`, a QEMU model of the Realtek ALC885/ALC889A in Mac Pros (its
widget graph taken from an Apple ALC889A, its jack settings from AppleHDA's own Mac configuration), on an ICH9 HD Audio
controller that the DSDT names `HDEF` and that reports `layout-id` 12, as a Mac Pro's firmware does. AppleHDA then uses
its stock Mac Pro layout. Output goes to macOS through CoreAudio. QEMU patch 0059.

</details>

<details>
<summary><b>VMqemu3d Tools: clipboard and files over a CPUID channel</b></summary>

VMqemu3d Tools is a small agent in Mac OS X (from [Ptolemy](https://github.com/dadanobel/ptolemy)'s Tools agent) that
talks to QEMU through a CPUID channel: clipboard and file transfer, no network needed.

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
<summary><b>With the hybrid x86 engine</b></summary>

`scripts/build-hybrid-engine.sh` clones VirtualIntelMacOnAppleSilicon at the pinned commit into `src/hybrid-hypervisor`,
applies `patches/hybrid-engine/` and builds the engine library; QEMU then links it:

```sh
HVDBT_ENGINE=$(sh scripts/build-hybrid-engine.sh) QEMU_BUILD=build-hvdbt QEMU_PREFIX=$PWD/prefix-qemu-hvdbt \
    bash scripts/build-qemu.sh
```

Build the app from `prefix-qemu-hvdbt` (`QEMU_PREFIX=prefix-qemu-hvdbt` for `scripts/build-product.sh`, as releases do).
The script signs that QEMU with the `com.apple.security.hypervisor` entitlement, copies the engine's licence into the
app and marks the app as carrying the engine; the app then offers each machine's switch (on by default) and starts
QEMU with `LC_HVDBT=1` when it is on.

</details>

<details>
<summary><b>Releases (GitHub Actions)</b></summary>

Actions > Release > Run workflow, with a version number. The workflow (`.github/workflows/release.yml`) builds
everything above, the hybrid engine included, on macOS 15 and publishes the zip as a release. It runs on GitHub's
`macos-15` runner, built with its newest Xcode 26. The Mac Edition ROM comes from three repository secrets, `VGABIOS_MAC_1`..`3` (the ROM gzipped, base64,
split because a secret holds at most 48 KB); the build stops if they are missing or the md5 differs.

</details>

<details>
<summary><b>Repository layout</b></summary>

| Path | What |
|---|---|
| `product/` | VMqemu3d.app (SwiftUI), Internet Recovery, the Tools installer and guest agent build, icon and screenshots |
| `patches/`, `patches/series` | the QEMU patch set over UTM's QEMU 10.0.12 |
| `patches/hybrid-engine/` | this project's changes to the hybrid x86 engine |
| `firmware/` | the AppleOvmfPkg firmware the app boots with (see its README); its source is the `firmware/AppleOvmfPkg` submodule |
| `scripts/` | building ANGLE, libepoxy, virglrenderer, the hybrid engine, QEMU, the Tools disk and the app |
| `guest/agent/` | the source of the Tools agent (`product/tools/pt-agent` is its build for Mac OS X) |

</details>

## Credits

<details>
<summary><b>Projects VMqemu3d builds on</b></summary>

- [QEMU](https://www.qemu.org), as [UTM](https://github.com/utmapp/UTM)'s QEMU 10.0.12 tree and UTM 5.0.8's patch,
  with this repository's patches on top (`patches/series`, `scripts/prepare-qemu.sh`).
- [VirtualIntelMacOnAppleSilicon](https://github.com/startergo/VirtualIntelMacOnAppleSilicon)'s HybridHypervisor
  (MIT): the optional hybrid x86 engine (patch 0084, `patches/hybrid-engine/`).
- [Ptolemy](https://github.com/dadanobel/ptolemy): VMqemu3d Tools is a port of its Tools agent (`guest/agent/`,
  patch 0018). Its Optics draw library (`src/optics`, commit `fd196a0`) was the draw decoder and Metal executor of
  the X1600 reference device used during development (patch 0007; not part of the app), and its handling of guest
  memory that the GPU owns informed the HD 5870's Metal path.
- [AppleOvmfPkg](https://github.com/startergo/AppleOvmfPkg), built on edk2's OVMF and OpenCorePkg: the firmware
  (`firmware/`). The recovery download follows OpenCorePkg's `macrecovery` and its `recovery_urls.txt` board-ids.
- [Mavericks Forever](https://mavericksforever.com): the identity, donated by dosdude1, that the app can use for the
  Mavericks installer's eligibility check.
- ANGLE (the display, OpenGL ES on Metal), libepoxy and virglrenderer, built by the release workflow and bundled.
- Register meanings for the emulated Radeons: Mesa (`r300_reg.h`, the r300/r600/evergreen drivers), Linux
  `radeon_reg.h`, and AMD's R3xx register reference and Evergreen ISA, cited where they are used.
- The sound codec's widget graph comes from an Apple ALC889A dump in
  [hda-emu](https://github.com/cmatsuoka/hda-emu)'s codec collection (`codecs/alc889a-macbook-pro-41`, patch 0059).
- Test programs: [piglit](https://gitlab.freedesktop.org/mesa/piglit), glmark2, Geeks3D's GpuTest.
- Libraries bundled with the engine, from Homebrew: GLib, pixman, libslirp, libusb, libssh, OpenSSL, libgcrypt and
  libgpg-error, Capstone, gettext's libintl and PCRE2.

</details>

## License

GPL-2.0-or-later, as QEMU: see [LICENSE](LICENSE). The firmware is edk2/OpenCorePkg code (BSD). The hybrid x86 engine
is MIT (its notice ships in the app as `HybridHypervisor-LICENSE.txt`) and is not part of this repository (it is cloned
at build time); its file `Monitor/x87_patan.h`, added by patches/hybrid-engine/0006 and derived from QEMU's
`fpu_helper.c`, is LGPL-2.1-or-later (shipped as `HybridHypervisor-x87_patan-LGPL-2.1.txt`). The HD 5870 PC video BIOS in patch 0051 is
AMD's. The HD 5870 Mac Edition video BIOS that release builds bundle is AMD's and Apple's (its EFI driver); it is not
part of this repository. The app icon is made from a photograph of snow leopard cubs. Mac OS X, OS X and macOS are
trademarks of Apple Inc.; VMqemu3d is not affiliated with Apple or AMD.

**Mac OS X's own license.** macOS itself is licensed by Apple's software license agreement, which allows it only on
Apple-branded computers: from OS X Lion on, up to two additional virtual instances on a Mac you own or control that
already runs macOS; for Mac OS X 10.6, only the Server edition allows virtualization (one license per copy, on
Apple-branded hardware). Run macOS guests on a Mac, and check the agreement of the version you use. This is not legal
advice.
