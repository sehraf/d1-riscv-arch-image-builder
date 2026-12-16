#!/bin/sh
# Sanity checks for a built image. The D1 boot chain itself cannot be
# emulated, so this checks everything around it.
#
# usage: smoke-test.sh [image.img]   (default: newest out/*.img)
set -eu
. "$(dirname "$0")/common.sh"

require_cmd sfdisk mdir mcopy mkimage gzip od fdtget lsinitcpio qemu-riscv64-static
export MTOOLS_SKIP_CHECK=1

# shellcheck disable=SC2012 # our own file names
image="${1:-$(ls -t "${OUT_DIR}"/archlinux-d1-*.img 2>/dev/null | head -n1)}"
[ -f "${image}" ] || die "no image found"

FAILED=0
ok() { printf '  \033[32mok\033[0m   %s\n' "$*"; }
fail() {
    printf '  \033[31mFAIL\033[0m %s\n' "$*"
    FAILED=1
}
check() {
    _msg="$1"
    shift
    if "$@" >/dev/null 2>&1; then ok "${_msg}"; else fail "${_msg}"; fi
}
fits() { # name size limit
    if [ "$2" -gt 0 ] && [ "$2" -le "$(($3))" ]; then
        ok "$1: $(($2 / 1048576)) MiB <= $((($3) / 1048576)) MiB"
    else
        fail "$1: $2 bytes does not fit into $(($3)) bytes"
    fi
}

tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT INT TERM

log "checking ${image}"

# --- partitions + U-Boot --------------------------------------------------------
sfdisk -d "${image}" >"${tmp}/parts"
check "p1 is an ESP" grep -qi 'type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B' "${tmp}/parts"
check "p2 is a riscv64 root partition" grep -qi 'type=72EC70A6-CF74-40E6-BD49-4BDA08E8F224' "${tmp}/parts"
check "eGON.BT0 header at 128 KiB" \
    sh -c "[ \"\$(dd if='${image}' bs=1 skip=$((128 * 1024 + 4)) count=8 status=none)\" = eGON.BT0 ]"

boot_start=$(sed -n 's/.*start= *\([0-9]*\),.*C12A7328.*/\1/Ip' "${tmp}/parts")
boot="${image}@@$((boot_start * 512))"

# --- boot partition ---------------------------------------------------------------
for f in boot.scr boot.cmd vmlinuz-linux initramfs-linux.img "dtbs/allwinner/${DEVICE_TREE}.dtb"; do
    check "/boot/${f}" mdir -i "${boot}" "::/${f}"
done
mcopy -n -i "${boot}" ::/boot.scr ::/vmlinuz-linux ::/initramfs-linux.img "${tmp}/"
check "boot.scr is a U-Boot script" sh -c "mkimage -l '${tmp}/boot.scr' | grep -q Script"
check "boot.scr loads ${DEVICE_TREE}" grep -q "${DEVICE_TREE}.dtb" "${tmp}/boot.scr"
check "boot.scr disables zswap (zram is used)" grep -q 'zswap.enabled=0' "${tmp}/boot.scr"
mcopy -n -i "${boot}" "::/dtbs/allwinner/${DEVICE_TREE}.dtb" "${tmp}/board.dtb"
if fdtget "${tmp}/board.dtb" /wifi-pwrseq reset-gpios >/dev/null 2>&1; then
    check "boot.scr has the WiFi power sequence workaround" grep -qE "^gpio (set|clear) P[A-G][0-9]+$" "${tmp}/boot.scr"
fi
# a UART without alias can steal ttyS0 from the console (see boot.cmd.in)
dt_aliases=" $(for p in $(fdtget -p "${tmp}/board.dtb" /aliases); do fdtget "${tmp}/board.dtb" /aliases "$p"; done | tr '\n' ' ') "
for node in $(fdtget -l "${tmp}/board.dtb" /soc | grep '^serial@'); do
    case "$(fdtget "${tmp}/board.dtb" "/soc/${node}" status 2>/dev/null || echo okay)" in
        okay | ok) ;;
        *) continue ;;
    esac
    case "${dt_aliases}" in
        *" /soc/${node} "*) ok "${node} has a serial alias in the DT" ;;
        *) check "boot.scr sets a serial alias for ${node}" \
            grep -qE "^fdt set /aliases serial[0-9]+ /soc/${node}$" "${tmp}/boot.scr" ;;
    esac
done

# --- memory layout of boot.scr --------------------------------------------------------
gzip -dc "${tmp}/vmlinuz-linux" >"${tmp}/Image"
# RISC-V Image header: image_size (incl. BSS) is a LE u64 at offset 16
kernel_mem=$(od -An -tu8 -j16 -N8 --endian=little "${tmp}/Image" | tr -d ' ')
fits "kernel (incl. BSS)" "${kernel_mem}" "${FDT_ADDR_R} - ${KERNEL_ADDR_R}"
fits "compressed kernel" "$(stat -c %s "${tmp}/vmlinuz-linux")" "${KERNEL_COMP_SIZE}"
fits "initramfs" "$(stat -c %s "${tmp}/initramfs-linux.img")" "${KERNEL_COMP_ADDR_R} - ${RAMDISK_ADDR_R}"
# early regulator, otherwise the console stays silent for ~40 s (see d1.conf).
# The image is an uncompressed cpio of the (already compressed) modules
# followed by the compressed main cpio; only lsinitcpio reads both.
mkdir "${tmp}/initramfs"
check "initramfs loads the fixed regulator early" \
    sh -c "cd '${tmp}/initramfs' && lsinitcpio -x '${tmp}/initramfs-linux.img' &&
           grep -qx fixed etc/modules-load.d/MODULES.conf"

# --- rootfs (still around after a build) ------------------------------------------------
if [ -d "${ROOTFS_DIR}/usr" ]; then
    kver=$(basename "$(dirname "$(ls "${ROOTFS_DIR}"/usr/lib/modules/*/pkgbase)")")
    check "kernel ${kver}: sunxi-mmc module" \
        sh -c "ls '${ROOTFS_DIR}/usr/lib/modules/${kver}'/kernel/drivers/mmc/host/sunxi-mmc.ko*"
    check "kernel ${kver}: rtw88_8723ds module" \
        sh -c "ls '${ROOTFS_DIR}/usr/lib/modules/${kver}'/kernel/drivers/net/wireless/realtek/rtw88/rtw88_8723ds.ko*"
    check "rtl8723d WiFi firmware" sh -c "ls '${ROOTFS_DIR}'/usr/lib/firmware/rtw88/rtw8723d_fw.bin*"
    check "no shared pacman keyring" test ! -e "${ROOTFS_DIR}/etc/pacman.d/gnupg"
    check "empty machine-id" test ! -s "${ROOTFS_DIR}/etc/machine-id"
    check "sshd enabled" test -L "${ROOTFS_DIR}/etc/systemd/system/multi-user.target.wants/sshd.service"
    # systemd skips the fsck of /boot (fstab pass 2) without it
    check "fsck.vfat for /boot" test -x "${ROOTFS_DIR}/usr/bin/fsck.vfat"
    check "clock epoch (no RTC)" test -f "${ROOTFS_DIR}/usr/lib/clock-epoch"

    # Arch RISC-V targets rv64gc; make sure that is still true by running
    # userland binaries on an emulated C906 (the D1's core)
    for cmd in "bash --version" "pacman -V" "systemctl --version" "gpg --version" "ssh -V"; do
        # shellcheck disable=SC2086
        set -- ${cmd}
        check "runs on thead-c906: ${cmd}" \
            qemu-riscv64-static -cpu thead-c906 -L "${ROOTFS_DIR}" "${ROOTFS_DIR}/usr/bin/$1" "$2"
    done
else
    log "no rootfs in ${ROOTFS_DIR}, skipping rootfs checks"
fi

[ "${FAILED}" = 0 ] || die "smoke test failed"
log "smoke test passed"
