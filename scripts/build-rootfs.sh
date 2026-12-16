#!/bin/sh
# Turn the Arch Linux RISC-V rootfs tarball into a bootable system:
# install kernel + network tools, apply files/rootfs and split /boot off.
#
# Needs root, arch-chroot and qemu-user binfmt for riscv64 (see build.sh).
set -eu
. "$(dirname "$0")/common.sh"

require_root
require_cmd bsdtar arch-chroot systemctl tar mountpoint mkimage fdtget

PACMAN="pacman --noconfirm --disable-sandbox"
QEMU_STATIC="$(command -v qemu-riscv64-static || true)"

cleanup() {
    if mountpoint -q "${ROOTFS_DIR}"; then
        umount -R "${ROOTFS_DIR}"
    fi
}
trap cleanup EXIT INT TERM

rootfs_tar="$(fetch "${ROOT_FS_URL}" "${ROOT_FS_SHA256}")"

log "extracting ${ROOT_FS}"
cleanup
clean_dir "${ROOTFS_DIR}"
clean_dir "${BOOTFS_DIR}"
mkdir -p "${ROOTFS_DIR}" "${BOOTFS_DIR}"
bsdtar -xpf "${rootfs_tar}" --numeric-owner --xattrs --acls --no-fflags -C "${ROOTFS_DIR}"
# arch-chroot wants a mount point
mount --bind "${ROOTFS_DIR}" "${ROOTFS_DIR}"

# binfmt entries without the F flag look up the interpreter inside the chroot
if [ -n "${QEMU_STATIC}" ]; then
    install -Dm755 "${QEMU_STATIC}" "${ROOTFS_DIR}/usr/bin/qemu-riscv64-static"
fi
arch-chroot "${ROOTFS_DIR}" /usr/bin/true ||
    die "cannot execute riscv64 binaries, is qemu-user binfmt registered?"

log "applying configuration"
tar -C "${TOP_DIR}/files/rootfs" --owner=0 --group=0 -cf - . |
    tar -C "${ROOTFS_DIR}" --no-overwrite-dir -xpf -
echo "${IMAGE_HOSTNAME}" >"${ROOTFS_DIR}/etc/hostname"
ln -sf /usr/share/zoneinfo/UTC "${ROOTFS_DIR}/etc/localtime"
if [ -n "${SSH_AUTHORIZED_KEYS}" ]; then
    install -Dm600 "${SSH_AUTHORIZED_KEYS}" "${ROOTFS_DIR}/root/.ssh/authorized_keys"
    chmod 700 "${ROOTFS_DIR}/root/.ssh"
fi

# Build a generic initramfs: autodetect would look at the build host. Once
# running on the board, the next kernel update uses the normal preset again.
preset="${ROOTFS_DIR}/etc/mkinitcpio.d/linux.preset"
echo 'default_options="-S autodetect"' >>"${preset}"

log "updating system and installing: ${PACKAGES} ${EXTRA_PACKAGES}"
# shellcheck disable=SC2086
{
    arch-chroot "${ROOTFS_DIR}" ${PACMAN} -Sy --needed archlinux-keyring
    arch-chroot "${ROOTFS_DIR}" ${PACMAN} -Su
    arch-chroot "${ROOTFS_DIR}" ${PACMAN} -S --needed ${PACKAGES} ${EXTRA_PACKAGES}
}

cp "${TOP_DIR}/files/rootfs/etc/mkinitcpio.d/linux.preset" "${preset}"

{
    echo "Board:    ${DEVICE_TREE}"
    echo "Rootfs:   ${ROOT_FS}"
    echo "Kernel:   $(arch-chroot "${ROOTFS_DIR}" pacman -Q linux | cut -d' ' -f2)"
    echo "U-Boot:   ${SOURCE_UBOOT} ${TAG_UBOOT} (${COMMIT_UBOOT})"
    echo "OpenSBI:  ${VERSION_OPENSBI}"
    echo
    echo "Installed packages:"
    arch-chroot "${ROOTFS_DIR}" pacman -Q
} >"${BUILD_DIR}/manifest.txt"
[ -d "${ROOTFS_DIR}/boot/dtbs/allwinner" ] || die "DTB hook did not run"

systemctl --root="${ROOTFS_DIR}" enable \
    systemd-networkd systemd-resolved systemd-timesyncd iwd sshd pacman-init

log "cleaning up"
cleanup
ln -sf ../run/systemd/resolve/stub-resolv.conf "${ROOTFS_DIR}/etc/resolv.conf"
rm -f "${ROOTFS_DIR}/usr/bin/qemu-riscv64-static"
rm -rf "${ROOTFS_DIR}/var/cache/pacman/pkg/"* "${ROOTFS_DIR}/var/lib/pacman/sync/"*
# image must not share keys and IDs: generated on first boot
rm -rf "${ROOTFS_DIR}/etc/pacman.d/gnupg"
rm -f "${ROOTFS_DIR}/etc/ssh/ssh_host_"*
: >"${ROOTFS_DIR}/etc/machine-id"
# The D1 boards have no battery-backed clock. systemd advances the clock at
# boot to the mtime of this file, so it starts at the build date instead of
# its own (older) built-in epoch until NTP is synced. A clock in the past
# makes pacman reject signatures and keys as "from the future".
touch "${ROOTFS_DIR}/usr/lib/clock-epoch"

log "creating boot.scr"
# WiFi power sequence workaround (see boot.cmd.in), only for boards that have
# one: reset-gpios = <&pio bank pin flags>, flags bit 0 = active low
dtb="${ROOTFS_DIR}/boot/dtbs/allwinner/${DEVICE_TREE}.dtb"
[ -f "${dtb}" ] || die "missing ${dtb}"
wifi_fixup='/WIFI_FIXUP_BEGIN/,/WIFI_FIXUP_END/d'
if wifi_reset=$(fdtget -t u "${dtb}" /wifi-pwrseq reset-gpios 2>/dev/null); then
    # shellcheck disable=SC2086
    set -- ${wifi_reset}
    [ $# = 4 ] || die "unexpected reset-gpios in ${dtb}: ${wifi_reset}"
    # U-Boot names the pin P<bank letter><pin>; releasing reset means driving
    # the inactive level: high for an active-low line
    gpio="P$(echo ABCDEFGHIJKLMN | cut -c $(($2 + 1)))$3"
    if [ $(($4 & 1)) = 1 ]; then action='set'; else action='clear'; fi
    log "WiFi enable pin: gpio ${action} ${gpio}"
    wifi_fixup="s/@WIFI_GPIO_ACTION@/${action}/;s/@WIFI_GPIO@/${gpio}/;/WIFI_FIXUP_/d"
fi
# Serial aliases (see boot.cmd.in): every enabled UART without an alias gets
# serial<N>, N = its hardware number (D1: UART0 at 0x2500000, 0x400 apart)
serial_aliases="${BUILD_DIR}/serial-aliases.cmd"
: >"${serial_aliases}"
aliased=" $(for p in $(fdtget -p "${dtb}" /aliases); do fdtget "${dtb}" /aliases "$p"; done | tr '\n' ' ') "
for node in $(fdtget -l "${dtb}" /soc | grep '^serial@'); do
    path="/soc/${node}"
    case "$(fdtget "${dtb}" "${path}" status 2>/dev/null || echo okay)" in
        okay | ok) ;;
        *) continue ;;
    esac
    case "${aliased}" in *" ${path} "*) continue ;; esac
    n=$(((0x${node#serial@} - 0x2500000) / 0x400))
    if fdtget "${dtb}" /aliases "serial${n}" >/dev/null 2>&1; then
        die "serial${n} is taken in ${dtb}, cannot alias ${path}"
    fi
    log "serial alias: serial${n} = ${path}"
    echo "fdt set /aliases serial${n} ${path}" >>"${serial_aliases}"
done
if [ -s "${serial_aliases}" ]; then
    serial_fixup='/SERIAL_FIXUP_/d'
else
    serial_fixup='/SERIAL_FIXUP_BEGIN/,/SERIAL_FIXUP_END/d'
fi
sed -e "/@SERIAL_ALIASES@/{" -e "r ${serial_aliases}" -e "d" -e "}" \
    -e "${serial_fixup}" \
    -e "${wifi_fixup}" \
    -e "s/@DEVICE_TREE@/${DEVICE_TREE}/g" \
    -e "s/@KERNEL_ADDR_R@/${KERNEL_ADDR_R}/" \
    -e "s/@FDT_ADDR_R@/${FDT_ADDR_R}/" \
    -e "s/@RAMDISK_ADDR_R@/${RAMDISK_ADDR_R}/" \
    -e "s/@KERNEL_COMP_ADDR_R@/${KERNEL_COMP_ADDR_R}/" \
    -e "s/@KERNEL_COMP_SIZE@/${KERNEL_COMP_SIZE}/" \
    "${TOP_DIR}/files/boot.cmd.in" | cat -s >"${ROOTFS_DIR}/boot/boot.cmd"
mkimage -A riscv -O linux -T script -C none -n "Arch Linux D1 boot script" \
    -d "${ROOTFS_DIR}/boot/boot.cmd" "${ROOTFS_DIR}/boot/boot.scr" >/dev/null

# /boot becomes its own (FAT) partition
find "${ROOTFS_DIR}/boot" -mindepth 1 -maxdepth 1 -exec mv -t "${BOOTFS_DIR}" {} +

log "rootfs: $(du -sh "${ROOTFS_DIR}" | cut -f1), boot: $(du -sh "${BOOTFS_DIR}" | cut -f1)"
ls -l "${BOOTFS_DIR}"
