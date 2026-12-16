#!/bin/sh
# Shared helpers, sourced by the scripts in this directory.

# shellcheck source=../consts.sh
. "$(cd "$(dirname "$0")/.." && pwd)/consts.sh"

log() {
    printf '\033[1;34m==>\033[0m %s\n' "$*" >&2
}

die() {
    printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2
    exit 1
}

require_root() {
    [ "$(id -u)" = 0 ] || die "$(basename "$0") must run as root (use ./build.sh)"
}

require_cmd() {
    for _cmd in "$@"; do
        command -v "${_cmd}" >/dev/null 2>&1 || die "missing command: ${_cmd}"
    done
}

# download URL to DL_DIR (once) and optionally verify its sha256
fetch() {
    _url="$1"
    _sha="$2"
    _file="${DL_DIR}/$(basename "${_url}")"
    [ -n "${_sha}" ] || die "no sha256 given for ${_url}"
    mkdir -p "${DL_DIR}"
    if [ ! -f "${_file}" ]; then
        log "downloading ${_url}"
        curl -fL --retry 3 -o "${_file}.part" "${_url}"
        mv "${_file}.part" "${_file}"
    fi
    echo "${_sha}  ${_file}" | sha256sum -c --quiet - ||
        die "checksum mismatch for ${_file}"
    echo "${_file}"
}

# rm -rf with a sanity check
clean_dir() {
    case "$1" in
    '' | / | "${TOP_DIR}") die "refusing to delete '$1'" ;;
    esac
    rm -rf "$1"
}
