#!/bin/sh
# shellcheck disable=SC2034
#
# Build configuration. Every value written as `: "${VAR:=default}"` can be
# overridden from the environment, e.g. `DEVICE_TREE=sun20i-d1-nezha ./build.sh`.
# The paths at the end are derived and fixed.

# --- Board -------------------------------------------------------------------
# Device tree of the target board. It selects the DT that U-Boot is built with
# and the kernel DTB that boot.scr loads. Available D1 boards:
#   sun20i-d1-clockworkpi-v3.14       sun20i-d1-lichee-rv-86-panel-720p
#   sun20i-d1-devterm-v3.14           sun20i-d1-lichee-rv-dock
#   sun20i-d1-dongshan-nezha-stu      sun20i-d1-lichee-rv
#   sun20i-d1-lichee-rv-86-panel-480p sun20i-d1-mangopi-mq-pro
#   sun20i-d1-nezha
: "${DEVICE_TREE:=sun20i-d1-lichee-rv-dock}"

# --- Sources (pinned) --------------------------------------------------------
: "${ROOT_FS:=archriscv-2026-08-27.tar.zst}"
: "${ROOT_FS_SHA256:=a2045c8b62232db2f60d8e4db610dbb5d9e12856dab0ba08634ad3d7cb7ad498}"
: "${ROOT_FS_URL:=https://riscv.mirror.pkgbuild.com/images/${ROOT_FS}}"

: "${VERSION_OPENSBI:=1.9}"
: "${SOURCE_OPENSBI:=https://github.com/riscv-software-src/opensbi/releases/download/v${VERSION_OPENSBI}/opensbi-${VERSION_OPENSBI}-rv-bin.tar.xz}"
# sha256 of the release tarball. 1.9: digest published by GitHub for the
# release asset. 1.4 (fallback, see README): GitHub publishes none for it, taken
# from the download on 2026-12-15. Other versions: set OPENSBI_SHA256.
case "${VERSION_OPENSBI}" in
1.9) : "${OPENSBI_SHA256:=7deb9e0ca589aa365b8588cae310f615dea68ba18b63917dd059b39577a59e9b}" ;;
1.4) : "${OPENSBI_SHA256:=58f429c1673e00ee97109c2348f3c5af293841ab820fe65cfc01f9ac1007cdc3}" ;;
*) : "${OPENSBI_SHA256:=}" ;;
esac

# Mainline U-Boot still has no D1 board support, smaeul's fork is the reference.
: "${SOURCE_UBOOT:=https://github.com/smaeul/u-boot}"
: "${TAG_UBOOT:=d1-2022-10-31}"
: "${COMMIT_UBOOT:=329e94f16ff84f9cf9341f8dfdff7af1b1e6ee9a}"
# set to something != 0 to build whatever the tag points to
: "${IGNORE_COMMITS:=0}"

# --- Image -------------------------------------------------------------------
: "${BOOT_SIZE_MIB:=1024}"     # FAT32 ESP mounted at /boot
: "${ROOT_HEADROOM_MIB:=256}"  # free space in the image, grows on first boot
: "${IMAGE_HOSTNAME:=licheerv}"
# dosfstools: without fsck.vfat systemd silently skips checking the FAT /boot
: "${PACKAGES:=linux mkinitcpio linux-firmware-realtek iwd openssh zram-generator dosfstools}"
: "${EXTRA_PACKAGES:=}"
# path to an authorized_keys file that is installed for root (optional)
: "${SSH_AUTHORIZED_KEYS:=}"

# --- boot.scr memory layout (DRAM starts at 0x40000000) ----------------------
# U-Boot's defaults are too tight for Arch's 51 MiB kernel (issue #32), so the
# boot script sets its own windows. smoke-test.sh checks that everything fits.
: "${KERNEL_ADDR_R:=0x40200000}"      # uncompressed kernel (booti moves it here anyway)
: "${FDT_ADDR_R:=0x46000000}"         # -> 94 MiB for the kernel incl. BSS
: "${RAMDISK_ADDR_R:=0x46100000}"     # initramfs
: "${KERNEL_COMP_ADDR_R:=0x4c000000}" # -> 95 MiB for the initramfs
: "${KERNEL_COMP_SIZE:=0x2000000}"    # 32 MiB for the compressed kernel

# --- Paths -------------------------------------------------------------------
TOP_DIR="$(cd "$(dirname "$0")" && pwd)"
while [ ! -f "${TOP_DIR}/consts.sh" ] && [ "${TOP_DIR}" != / ]; do
    TOP_DIR="$(dirname "${TOP_DIR}")"
done
: "${BUILD_DIR:=${TOP_DIR}/build}"
: "${DL_DIR:=${BUILD_DIR}/dl}"
: "${OUT_DIR:=${TOP_DIR}/out}"
BOARD="${DEVICE_TREE#sun20i-d1-}"
ROOTFS_DIR="${BUILD_DIR}/rootfs"
BOOTFS_DIR="${BUILD_DIR}/bootfs"
UBOOT_BIN="${OUT_DIR}/u-boot-sunxi-with-spl-${BOARD}.bin"

# only for the U-Boot build; passed to make explicitly instead of exporting
# them, which would leak into arch-chroot, pacman hooks and mkinitcpio
CROSS_COMPILE='riscv64-linux-gnu-'
UBOOT_ARCH='riscv'
NPROC="$(nproc)"
