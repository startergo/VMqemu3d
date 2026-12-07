# firmware

The firmware VMqemu3d boots Mac OS X with: AppleOvmfPkg, a separate project that builds OVMF (edk2) with the Apple
boot pieces built in (HFS+, boot policy, SMBIOS/DataHub identity, console, fat-binary loader), so Mac OS X starts
without OpenCore or Clover. The files contain only edk2/OpenCorePkg code (BSD-2-Clause-Patent / BSD-3-Clause), no
Apple binaries.

| File | sha1 |
|---|---|
| `OVMF_CODE-DEBUG.fd` | `f2ed3729da76faa57a1c20b90fac4589a6f3c512` |
| `OVMF_VARS-DEBUG.fd` | `b62e676c9317a32aaa9ee1d76268d8c55663bd6e` |

Source: the `AppleOvmfPkg` submodule here (`firmware/AppleOvmfPkg`, github.com/startergo/AppleOvmfPkg at commit
`5dec8cb`), built with its `tools/build-ovmf.sh DEBUG` (2026-12-07, md5 `0f99f1d6`). It adds what the HD 5870 Mac
Edition ROM's UGA-only EFI driver needs: no 64-bit PCI window by default, so the card's 64-bit BARs stay below 4 GiB
(fw_cfg `opt/ovmf/X-PciMmio64Mb` still opens one); Apple's DevicePathPropertyDatabase; GOP over UGA and a minimal
AppleGraphicsPolicy; per-display `@N,<name>` properties. The card's framebuffer is handed to boot.efi and the kernel
only when it lies inside one of the card's memory BARs below 4 GiB (with a 64-bit PCI window the ROM's EFI driver
reported VRAM above 4 GiB from the BAR's low 32 bits, and the 10.6.4 kernel drew its console into RAM). Discs with
only an Apple Partition Map (the Snow Leopard Server 10.6.3 install disc) are read through OpenCorePkg's
OpenPartitionDxe. With the ROM the card shows the firmware's console and boot.efi, and the 10.6.4 restore DVD's ATI
driver gets `ATY,bin_image` and the display properties. It also carries the 10.6.4 DVD's two kernel fixes (a low page,
the `slto_us` limit).

To update: move the submodule to the new AppleOvmfPkg commit (`git -C firmware/AppleOvmfPkg checkout <commit>`, then
`git add firmware/AppleOvmfPkg`), copy that commit's `OVMF_CODE-DEBUG.fd` and `OVMF_VARS-DEBUG.fd` (its CI run, or its
`tools/build-ovmf.sh DEBUG` `out/`) here, and update the table and the commit above. The release workflow checks that
this file names the submodule's commit.

The VARS file is a template: VMqemu3d gives every machine its own copy (its NVRAM). The firmware's default
`boot-args` (written when a machine's NVRAM has none) are `-v keepsyms=1 debug=0x108 serial=3 slto_us=<margin>
arch=x86_64`. The margin is the largest TLB-shootdown timeout the 10.6 kernel holds in its 32-bit fields: 2080000 us
(2.08 s) at the 1.2 GHz TSC (250 ms is the kernel's own default; 4 s overflowed and made a contended wait panic
"clear_wait_internal: deadlock"). Boot-args without `slto_us=` get it appended, the rest kept; an `slto_us` above the
limit is replaced; a smaller one is left alone.
