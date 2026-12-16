#!/bin/bash
# Write an image to an SD card.
#
# usage: ./flash.sh <archlinux-d1-*.img[.zst]> /dev/<device>
set -euo pipefail

IMAGE="${1:-}"
DEVICE="${2:-}"
: "${SUDO=sudo}"

die() {
    echo "ERROR: $*" >&2
    exit 1
}

[ -f "${IMAGE}" ] || die "usage: $0 <image.img[.zst]> /dev/<device>"
[ -b "${DEVICE}" ] || die "'${DEVICE}' is not a block device"
[ "$(lsblk -dno TYPE "${DEVICE}")" = disk ] || die "'${DEVICE}' is not a whole disk (use e.g. /dev/sdX, not /dev/sdX1)"
if [ -n "$(lsblk -no MOUNTPOINTS "${DEVICE}" | tr -d '[:space:]')" ]; then
    die "'${DEVICE}' has mounted partitions, unmount them first"
fi

# Check the image before anything on the card is touched
if [ -f "${IMAGE}.sha256" ]; then
    echo "Checking ${IMAGE}.sha256 ..."
    (cd "$(dirname "${IMAGE}")" && sha256sum -c --quiet "$(basename "${IMAGE}").sha256") ||
        die "checksum mismatch, the image is damaged"
fi
case "${IMAGE}" in
*.zst)
    command -v zstd >/dev/null || die "zstd is needed to decompress ${IMAGE}"
    echo "Testing ${IMAGE} ..."
    zstd -tq "${IMAGE}" || die "${IMAGE} cannot be decompressed"
    ;;
esac

lsblk -o NAME,SIZE,MODEL,TRAN "${DEVICE}"
echo "Writing ${IMAGE} to ${DEVICE}, this will REMOVE EVERYTHING on it!"
printf 'Continue? (y/N): '
read -r confirm
case "${confirm}" in
y | Y) ;;
*) exit 1 ;;
esac

# Remove all old signatures, including the backup GPT in the last sectors of
# the card. The image does not reach that far, so the old backup GPT would
# otherwise stay on the card next to the new primary one.
${SUDO} wipefs --all --quiet "${DEVICE}"

case "${IMAGE}" in
*.zst) zstd -dc "${IMAGE}" ;;
*) cat "${IMAGE}" ;;
esac | ${SUDO} dd of="${DEVICE}" bs=4M iflag=fullblock oflag=direct conv=fsync status=progress
sync
${SUDO} blockdev --rereadpt "${DEVICE}" || true
echo "Done. The root partition grows to the size of the card on first boot."
