#!/bin/sh
# Build an Arch Linux image for Allwinner D1 boards.
#
# Every step runs in a container, so the host only needs docker (or podman,
# CONTAINER=podman) and qemu-user binfmt for riscv64
# (Arch: qemu-user-static-binfmt, Debian/Ubuntu: qemu-user-static).
# CI runs exactly this script.
#
# usage: ./build.sh [all|uboot|rootfs|image|test|clean]
#   all     U-Boot (if not built yet), rootfs, image and smoke test (default)
#   uboot   (re)build U-Boot
#   rootfs  (re)build the root file system
#   image   assemble out/*.img(.zst) from the last rootfs
#   test    run the smoke test on the newest image
#   clean   remove build/ (contains root-owned files)
#
# Configuration: see consts.sh (most values can be set from the environment).
set -eu
cd "$(dirname "$0")"
. ./consts.sh

: "${CONTAINER:=docker}"
UBOOT_CONTAINER='docker.io/library/debian:bookworm'
ARCH_CONTAINER='docker.io/library/archlinux:latest'

UBOOT_DEPS='make gcc gcc-riscv64-linux-gnu bc bison flex swig python3 python3-dev python3-setuptools python3-pyelftools libssl-dev libgnutls28-dev uuid-dev git curl ca-certificates xz-utils'
ARCH_DEPS='arch-install-scripts qemu-user-static libarchive dosfstools mtools e2fsprogs util-linux zstd uboot-tools dtc curl mkinitcpio'

# configuration passed into the containers
CONFIG_VARS='DEVICE_TREE ROOT_FS ROOT_FS_SHA256 ROOT_FS_URL VERSION_OPENSBI
    SOURCE_OPENSBI OPENSBI_SHA256 SOURCE_UBOOT TAG_UBOOT COMMIT_UBOOT
    IGNORE_COMMITS BOOT_SIZE_MIB ROOT_HEADROOM_MIB IMAGE_HOSTNAME PACKAGES
    EXTRA_PACKAGES KERNEL_ADDR_R FDT_ADDR_R RAMDISK_ADDR_R KERNEL_COMP_ADDR_R
    KERNEL_COMP_SIZE'

log() {
    printf '\033[1;32m==>\033[0m %s\n' "$*" >&2
}

# run_container <image> <privileged:0|1> <install deps cmd> <commands>
run_container() {
    _image="$1"
    _privileged="$2"
    _deps="$3"
    _cmds="$4"

    set -- --rm -v "${PWD}:/work" -w /work
    [ "${_privileged}" = 1 ] && set -- "$@" --privileged
    [ -t 0 ] && set -- "$@" -t
    for _var in ${CONFIG_VARS}; do
        eval "set -- \"\$@\" -e \"${_var}=\${${_var}}\""
    done
    if [ -n "${SSH_AUTHORIZED_KEYS}" ]; then
        mkdir -p build
        cp "${SSH_AUTHORIZED_KEYS}" build/authorized_keys
        set -- "$@" -e SSH_AUTHORIZED_KEYS=/work/build/authorized_keys
    fi

    # hand everything except the rootfs (needs root ownership) back to the user
    _chown="find build out -path build/rootfs -prune -o -exec chown $(id -u):$(id -g) {} + 2>/dev/null || true"

    "${CONTAINER}" pull -q "${_image}" >/dev/null
    "${CONTAINER}" run "$@" "${_image}" sh -euc "
        trap '${_chown}' EXIT
        mkdir -p build out
        ${_deps} >/dev/null
        ${_cmds}"
}

stage_uboot() {
    log "building U-Boot for ${DEVICE_TREE}"
    run_container "${UBOOT_CONTAINER}" 0 \
        "apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -qq -y --no-install-recommends ${UBOOT_DEPS}" \
        'scripts/build-uboot.sh'
}

stage_arch() {
    run_container "${ARCH_CONTAINER}" 1 \
        "pacman -Syu --noconfirm --needed ${ARCH_DEPS}" \
        "$1"
}

STAGE="${1:-all}"
case "${STAGE}" in
all)
    [ -f "${UBOOT_BIN}" ] || stage_uboot
    log "building rootfs and image"
    stage_arch 'scripts/build-rootfs.sh && scripts/build-image.sh && scripts/smoke-test.sh'
    ;;
uboot) stage_uboot ;;
rootfs) stage_arch 'scripts/build-rootfs.sh' ;;
image) stage_arch 'scripts/build-image.sh' ;;
test) stage_arch 'scripts/smoke-test.sh' ;;
# build/ holds root-owned files; a container is the portable way to be root
clean) run_container "${ARCH_CONTAINER}" 0 ':' 'rm -rf build/*' ;;
*)
    sed -n '/^# usage/,/^# Configuration/p' "$0" | sed 's/^# \{0,1\}//'
    exit 1
    ;;
esac

log "done"
ls -lh out/ 2>/dev/null || true
