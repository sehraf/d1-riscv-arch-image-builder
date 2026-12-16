#!/bin/sh
# Build u-boot-sunxi-with-spl.bin (SPL + OpenSBI + U-Boot) for DEVICE_TREE.
#
# The pinned U-Boot (2022) does not build with current toolchains, so this is
# meant to run inside debian:bookworm (see build.sh / CI).
set -eu
. "$(dirname "$0")/common.sh"

require_cmd git make curl tar xz grep "${CROSS_COMPILE}gcc"
mkdir -p "${BUILD_DIR}" "${OUT_DIR}"

# --- OpenSBI (binary release, generic platform) ------------------------------
opensbi_tar="$(fetch "${SOURCE_OPENSBI}" "${OPENSBI_SHA256}")"
fw_dynamic="${BUILD_DIR}/fw_dynamic-${VERSION_OPENSBI}.bin"
tar -xJOf "${opensbi_tar}" \
    "opensbi-${VERSION_OPENSBI}-rv-bin/share/opensbi/lp64/generic/firmware/fw_dynamic.bin" \
    >"${fw_dynamic}"
log "using OpenSBI ${VERSION_OPENSBI}"

# --- U-Boot ------------------------------------------------------------------
src="${BUILD_DIR}/u-boot"
# re-clone when the pin changed (or, with IGNORE_COMMITS, when the tag did)
if [ -d "${src}/.git" ]; then
    if [ "${IGNORE_COMMITS}" = 0 ]; then
        [ "$(git -C "${src}" rev-parse HEAD)" = "${COMMIT_UBOOT}" ] || clean_dir "${src}"
    else
        [ "$(git -C "${src}" describe --tags --exact-match 2>/dev/null)" = "${TAG_UBOOT}" ] ||
            clean_dir "${src}"
    fi
fi
if [ ! -d "${src}/.git" ]; then
    log "cloning U-Boot ${TAG_UBOOT}"
    git clone --depth 1 -b "${TAG_UBOOT}" "${SOURCE_UBOOT}" "${src}"
fi
if [ "${IGNORE_COMMITS}" = 0 ] && [ "$(git -C "${src}" rev-parse HEAD)" != "${COMMIT_UBOOT}" ]; then
    die "U-Boot tag ${TAG_UBOOT} no longer points to ${COMMIT_UBOOT}"
fi

git -C "${src}" checkout -q -- .
for patch in "${TOP_DIR}"/patches/u-boot/*.patch; do
    [ -f "${patch}" ] || continue
    log "applying $(basename "${patch}")"
    git -C "${src}" apply "${patch}"
done

obj="${BUILD_DIR}/u-boot-${BOARD}"
clean_dir "${obj}"
mkdir -p "${obj}"

umake() {
    make -C "${src}" O="${obj}" ARCH="${UBOOT_ARCH}" CROSS_COMPILE="${CROSS_COMPILE}" "$@"
}

log "configuring U-Boot for ${DEVICE_TREE}"
umake nezha_defconfig
# - use the DT of the selected board. nezha_defconfig sets all three, and the
#   FIT image (SPL -> OpenSBI -> U-Boot) only contains the OF_LIST ones
# - the watchdog is autostarted on RISC-V and resets the board while a large
#   initramfs is still loading (see issue #32), Linux takes care of it later
cat >>"${obj}/.config" <<EOF
CONFIG_DEFAULT_DEVICE_TREE="${DEVICE_TREE}"
CONFIG_OF_LIST="${DEVICE_TREE}"
CONFIG_SPL_OF_LIST="${DEVICE_TREE}"
# CONFIG_WATCHDOG_AUTOSTART is not set
EOF
umake olddefconfig
for opt in DEFAULT_DEVICE_TREE OF_LIST SPL_OF_LIST; do
    grep -qx "CONFIG_${opt}=\"${DEVICE_TREE}\"" "${obj}/.config" ||
        die "could not set CONFIG_${opt} to ${DEVICE_TREE}"
done
grep -qx 'CONFIG_WATCHDOG_AUTOSTART=y' "${obj}/.config" &&
    die "could not disable CONFIG_WATCHDOG_AUTOSTART"

log "building U-Boot"
umake OPENSBI="${fw_dynamic}" -j "${NPROC}"

# the FIT image must describe exactly the selected DT (it used to be Nezha's)
# (descriptions of its fdt images and configurations, e.g. "sun20i-d1-nezha")
fit_dts="$("${obj}/tools/mkimage" -l "${obj}/u-boot.itb" |
    sed -n 's/^ *Description: *\(sun20i-[a-z0-9.-]*\)$/\1/p' | sort -u | tr '\n' ' ')"
[ "${fit_dts}" = "${DEVICE_TREE} " ] ||
    die "u-boot.itb contains device trees '${fit_dts}', expected '${DEVICE_TREE}'"
log "U-Boot device tree: ${DEVICE_TREE}"

cp "${obj}/u-boot-sunxi-with-spl.bin" "${UBOOT_BIN}"
log "done: ${UBOOT_BIN}"
