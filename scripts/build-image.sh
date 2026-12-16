#!/bin/sh
# Assemble the SD card image from build/rootfs + build/bootfs + U-Boot.
#
# No loop devices or mounts: file systems are created from directories
# (mkfs.ext4 -d, mcopy) and written into the image file at their offsets.
set -eu
. "$(dirname "$0")/common.sh"

require_root # mkfs.ext4 -d keeps file ownership only when run as root
require_cmd mkfs.vfat mcopy mkfs.ext4 sfdisk truncate zstd sha256sum

MIB=1048576
SECTOR=512
BOOT_START_MIB=16 # U-Boot lives at 128 KiB, keep clear of it

[ -d "${ROOTFS_DIR}/usr" ] || die "no rootfs in ${ROOTFS_DIR}, run build-rootfs.sh first"
[ -f "${BOOTFS_DIR}/boot.scr" ] || die "no boot files in ${BOOTFS_DIR}"
[ -f "${UBOOT_BIN}" ] || die "missing ${UBOOT_BIN}, run build-uboot.sh first"

uboot_size=$(stat -c %s "${UBOOT_BIN}")
[ $((128 * 1024 + uboot_size)) -le $((BOOT_START_MIB * MIB)) ] ||
    die "U-Boot is too large (${uboot_size} bytes)"

work="${BUILD_DIR}/image"
clean_dir "${work}"
mkdir -p "${work}" "${OUT_DIR}"

# --- boot: FAT32 (ESP type, keeps UEFI possible later) -----------------------
boot_used_mib=$(du -sm "${BOOTFS_DIR}" | cut -f1)
[ "${boot_used_mib}" -lt "${BOOT_SIZE_MIB}" ] || die "boot files do not fit into ${BOOT_SIZE_MIB} MiB"
log "creating boot file system (${BOOT_SIZE_MIB} MiB, ${boot_used_mib} MiB used)"
mkfs.vfat -F 32 -n BOOT -C "${work}/boot.fs" $((BOOT_SIZE_MIB * 1024)) >/dev/null
mcopy -i "${work}/boot.fs" -s -m "${BOOTFS_DIR}"/* ::/

# --- root: ext4 ---------------------------------------------------------------
root_used_mib=$(du -sm "${ROOTFS_DIR}" | cut -f1)
root_size_mib=$((root_used_mib * 115 / 100 + ROOT_HEADROOM_MIB))
log "creating root file system (${root_size_mib} MiB, ${root_used_mib} MiB used)"
mkfs.ext4 -q -L root -d "${ROOTFS_DIR}" "${work}/root.fs" "${root_size_mib}M"

# --- disk image -----------------------------------------------------------------
root_start_mib=$((BOOT_START_MIB + BOOT_SIZE_MIB))
image_size_mib=$((root_start_mib + root_size_mib + 1)) # +1: backup GPT
image="${OUT_DIR}/archlinux-d1-${BOARD}-$(date -u +%Y%m%d).img"

log "assembling ${image} (${image_size_mib} MiB)"
rm -f "${image}" "${image}.zst" "${image}.zst.sha256" "${image%.img}.manifest.txt"
truncate -s "${image_size_mib}M" "${image}"
sfdisk --quiet "${image}" <<EOF
label: gpt
start=$((BOOT_START_MIB * MIB / SECTOR)), size=$((BOOT_SIZE_MIB * MIB / SECTOR)), type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="boot"
start=$((root_start_mib * MIB / SECTOR)), size=$((root_size_mib * MIB / SECTOR)), type=72EC70A6-CF74-40E6-BD49-4BDA08E8F224, name="root"
EOF
dd if="${work}/boot.fs" of="${image}" bs=1M seek="${BOOT_START_MIB}" conv=notrunc,sparse status=none
dd if="${work}/root.fs" of="${image}" bs=1M seek="${root_start_mib}" conv=notrunc,sparse status=none
dd if="${UBOOT_BIN}" of="${image}" bs=1024 seek=128 conv=notrunc status=none
clean_dir "${work}"

cp "${BUILD_DIR}/manifest.txt" "${image%.img}.manifest.txt"

log "compressing"
zstd -q -T0 -9 --force "${image}" -o "${image}.zst"
(cd "${OUT_DIR}" && sha256sum "$(basename "${image}.zst")" >"$(basename "${image}.zst").sha256")

ls -lh "${image}" "${image}.zst"
