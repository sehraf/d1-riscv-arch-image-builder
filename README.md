# Arch Linux image builder for Allwinner D1 boards (Sipeed Lichee RV & co.)

Builds a bootable, network-ready [Arch Linux RISC-V](https://archriscv.felixc.at) SD card image for boards based on the Allwinner D1, first and foremost the Sipeed Lichee RV (Dock).

- **Kernel:** Arch's own `linux` package from the RISC-V repos, updated by `pacman -Syu` like on any other Arch system.
- **Boot chain:** U-Boot SPL → OpenSBI → U-Boot ([smaeul's D1 branch](https://github.com/smaeul/u-boot)) → `boot.scr` → kernel.
- **WiFi:** the on-board RTL8723DS is supported by the mainline `rtw88_8723ds` driver, so no out-of-tree module is needed any more.
- **Network:** `systemd-networkd` with DHCP for USB Ethernet and WiFi, `iwd`, and `sshd`. `zram` swap is enabled (and zswap disabled, so pages are not compressed twice).
- **First boot:** the root partition grows to the size of the SD card.

Find **prebuilt images** under [Releases](https://github.com/sehraf/d1-riscv-arch-image-builder/releases).

> **Status:** this project is not maintained. The rewrite in December 2026 was a one-off refresh, tested on a Lichee RV Dock; it may well stay the last one. Issues and pull requests can go unanswered for a long time. Since the kernel and all packages come from Arch, an older image is still a fine starting point: run `pacman -Syu`.

## Quick start

1. Download `archlinux-d1-<board>-<date>.img.zst` and check it with `sha256sum -c *.sha256`.
2. Write it to an SD card (≥ 4 GB):
   ```sh
   ./flash.sh archlinux-d1-lichee-rv-dock-<date>.img.zst /dev/sdX
   # or: zstdcat archlinux-d1-*.img.zst | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
   ```
3. Boot the board. The serial console (UART0, 115200 8N1) shows everything from U-Boot on. There is no HDMI output: the mainline device trees do not describe the D1's HDMI controller yet, so use the serial console or SSH.
4. Log in as `root` with password `archriscv`, and change the password.

The first boot takes longer, because the root partition is grown and the pacman keyring is initialized (`pacman-init.service`, about 4 minutes on the D1). The login prompt appears before that is done; `pacman` works once `systemctl is-active pacman-init` reports `active`.

### Network

- **USB Ethernet** gets an address via DHCP automatically.
- **WiFi:** run `iwctl station wlan0 connect <SSID>`. DHCP is handled by `systemd-networkd`.
- **SSH:** `sshd` is running, but OpenSSH does not allow root logins with a password. Either add your key to `/root/.ssh/authorized_keys`, create a user, or build the image with `SSH_AUTHORIZED_KEYS` (see below).

### Good to know

- Most D1 boards have only 512 MiB RAM (Nezha: 1 GiB), and the generic Arch kernel takes a fair share of it. `zram` swap is enabled. D1**s** boards with 64 MiB RAM are not supported.
- Kernel updates just work: a pacman hook copies the device trees to `/boot/dtbs` after every kernel update.
- `/boot` is a FAT32 partition, 1 GiB in size. U-Boot runs `/boot/boot.scr`. To change kernel arguments, edit `/boot/boot.cmd` and regenerate `boot.scr` with the `mkimage` command at the top of that file (package `uboot-tools`).
- Booting takes about 2.5 minutes to the login prompt. The serial console stays silent for about 20–25 seconds after `Starting kernel ...` while the kernel and the 62 MiB initramfs are unpacked: Arch's kernel prints only warnings and errors to the console. Add `loglevel=7` to the kernel arguments to see the full log.
- The boards have no battery-backed clock. Until NTP has synced (needs network), the clock starts at the build date of the image.
- Bluetooth (RTL8723DS) is detected, but its firmware `rtl_bt/rtl8723ds_fw.bin` is not part of `linux-firmware`, so it does not work out of the box.

## Building the image yourself

Requirements:
- `docker` (or `podman` as root with `CONTAINER=podman ./build.sh`; rootless podman is untested and leaves files owned by a sub-UID).
- qemu-user binfmt support for riscv64: `qemu-user-static-binfmt` on Arch, `qemu-user-static` on Debian/Ubuntu.

Everything else runs in containers. The build creates no loop devices and mounts nothing on the host.

```sh
./build.sh          # -> out/archlinux-d1-<board>-<date>.img(.zst)
./flash.sh out/archlinux-d1-*.img.zst /dev/sdX
```

`./build.sh` also takes single stages: `uboot`, `rootfs`, `image`, `test`, and `clean`. CI runs exactly the same script.

All settings live in [`consts.sh`](consts.sh) and can be overridden from the environment:

| Variable | Default | |
|---|---|---|
| `DEVICE_TREE` | `sun20i-d1-lichee-rv-dock` | board, see `consts.sh` for the list |
| `EXTRA_PACKAGES` | – | additional packages to install |
| `SSH_AUTHORIZED_KEYS` | – | file installed as `/root/.ssh/authorized_keys` |
| `IMAGE_HOSTNAME` | `licheerv` | |
| `BOOT_SIZE_MIB` | `1024` | size of `/boot` |
| `ROOT_HEADROOM_MIB` | `256` | free space in the root file system of the image (it grows on first boot anyway) |
| `PACKAGES` | kernel, firmware, network, … | base package list, see `consts.sh` (`EXTRA_PACKAGES` adds to it) |
| `VERSION_OPENSBI`, `OPENSBI_SHA256` | `1.9`, pinned | checksums for 1.9 and 1.4 are built in, other versions need `OPENSBI_SHA256` |
| `CONTAINER` | `docker` | container runtime used by `build.sh` |
| `ROOT_FS`, `ROOT_FS_SHA256` | pinned rootfs | from [archriscv images](https://riscv.mirror.pkgbuild.com/images/) |

Example: `DEVICE_TREE=sun20i-d1-nezha SSH_AUTHORIZED_KEYS=~/.ssh/id_ed25519.pub ./build.sh`

### Layout of the repository

| Path | |
|---|---|
| `build.sh` | entry point, runs the scripts below in containers |
| `scripts/build-uboot.sh` | OpenSBI (release binary) + U-Boot with the device tree of the selected board, built in `debian:bookworm` because the 2022 U-Boot does not build with current toolchains |
| `scripts/build-rootfs.sh` | rootfs tarball → updated system with kernel (`arch-chroot` via qemu-user) |
| `scripts/build-image.sh` | partitions and file systems from directories (`mkfs.ext4 -d`, `mcopy`) |
| `scripts/smoke-test.sh` | checks the image: layout, U-Boot header, boot files, memory layout, runs userland on an emulated C906 |
| `files/` | `boot.cmd` template and configuration files for the rootfs |
| `patches/u-boot/` | patches applied on top of the pinned U-Boot |

### Image layout

| Offset | Content |
|---|---|
| 128 KiB | `u-boot-sunxi-with-spl.bin` (SPL + OpenSBI + U-Boot) |
| 16 MiB | p1: FAT32 ESP, `/boot`, 1 GiB |
| after p1 | p2: ext4, `/`, GPT type "Linux root (RISC-V-64)"; grows on first boot via `systemd-repart` |

### Why `boot.scr` and not extlinux / UEFI

U-Boot's built-in defaults for the D1 cannot boot Arch's kernel (see [#32](https://github.com/sehraf/d1-riscv-arch-image-builder/issues/32), thanks to LekKit for the analysis):
- `kernel_comp_addr_r` is missing, so the gzip-compressed `vmlinuz` cannot be unpacked.
- The load addresses are too close together for a 51 MiB kernel plus initramfs.
- The watchdog resets the board while a large initramfs is still loading.
- The device tree compiled into U-Boot is from 2022.
- The memory node is only added to U-Boot's own device tree (by the SPL), not to the one shipped with the kernel. The kernel then finds no RAM and panics in `paging_init`.

`boot.scr` sets its own memory layout and loads the kernel's device tree. The watchdog is disabled at build time. A small U-Boot patch ([`patches/u-boot/`](patches/u-boot/)) adds the memory node to every device tree U-Boot boots with.

`boot.scr` also patches the kernel's device tree before booting. The build script generates these fixups for the selected board and leaves out the ones the board does not need:
- **Serial aliases:** only UART0 has an alias (`serial0`). The UART pins depend on a regulator that Arch builds as a module, so the UARTs are probed late and in random order. A UART without an alias (UART1, used for Bluetooth on most boards) takes `ttyS0` if it wins. The console then ends up on the wrong UART and the board looks hung while it is in fact running. `boot.scr` gives every enabled UART the alias of its number.
- **WiFi power sequence:** Linux 6.13 to 7.3 cannot use the WiFi reset GPIO on Allwinner (three GPIO cells), so the SDIO WiFi never shows up. `boot.scr` removes the reset GPIO from the device tree and lets U-Boot release the reset itself (`gpio set`). A `gpio-hog` does not work: 7.3 misreads it on Allwinner and the pin controller fails to probe. Fixed in Linux 7.4 (586a87701101), after which this fixup can go.

UEFI would be another layer on top of the same U-Boot, and Arch's RISC-V `vmlinuz` is not an EFI binary. `/boot` is an ESP anyway, so GRUB could be added later without repartitioning.

## Releases (maintainers)

There is no scheduled build. To publish an image, run the *Build image* workflow manually with `release` checked, or push a `v*` tag. Pushes and pull requests only build and test the image.

## Troubleshooting

- **`mmc_load_image_raw_sector: mmc block read error` from the SPL:** the SPL could not load U-Boot from the card. Re-seat the SD card (clean its contacts if needed) or try another card.
- **Hangs after the SPL, before U-Boot prints its banner:** that is where OpenSBI starts; try `VERSION_OPENSBI=1.4`.
- **Nothing after `Starting kernel ...`:** 20–25 seconds of silence are normal (see above). If nothing shows up after three minutes, check whether the board is really stuck: after the next boot, `journalctl --list-boots` shows whether the silent boot reached the root filesystem. To see the kernel log, stop U-Boot's countdown and run the commands from `/boot/boot.cmd` by hand with `loglevel=7` added to `bootargs`.
- **Other boards:** U-Boot and `boot.scr` (device tree, WiFi and serial fixups) are built for one board, so an image only fits the board it was built for. Build your own with `DEVICE_TREE=<board> ./build.sh`. Only the Lichee RV Dock has been tested on hardware.

## Related projects

- Make-based approach: [hyx0329/riscv-archlinux-d1](https://github.com/hyx0329/riscv-archlinux-d1)
- StarFive VisionFive 2: [forum thread](https://forum.rvspace.org/t/arch-linux-image-for-visionfive-2/1459), [thefossguy/archlinux-visionfive2](https://github.com/thefossguy/archlinux-visionfive2)
- Have a look at the forks, too.

Special thanks to **smaeul** for all the D1 work, and to the Arch Linux RISC-V port (felixonmars and contributors).

## History

- **12.2026:** Rewrite. Arch's repo kernel instead of a custom build, mainline WiFi, `boot.scr` with its own memory layout, image creation without loop devices, a CI that runs the same build script as local builds, and manual releases.
- **2024–2025:** Building on Debian ([#34](https://github.com/sehraf/d1-riscv-arch-image-builder/pull/34)) and updated upstreams ([#36](https://github.com/sehraf/d1-riscv-arch-image-builder/pull/36)). Thanks to NekoRouter and Bram Oosterlynck! The rewrite replaced both, but they kept the old scripts working in the meantime.
- **07.2023:** Mainline kernel 6.4 fully supports the D1, OpenSBI 1.3.
- **11.2022:** U-Boot without boot0, WiFi working again.
- **2022:** First versions, based on smaeul's kernel/U-Boot branches and the out-of-tree rtl8723ds driver.
