#!/usr/bin/env bash
# A family's package list installed in a container of Pin Pen's: the base's
# package manager picks the family, dnf Fedora's, apt-get Debian's, and pacman
# Arch's, and `<family>.list` from the directory given is installed whole, the
# build container's from packages/ and a check container's from check/.
#
# Usage: `bash setup.bash <dir>`.
#
# An Arch base ships no pacman keyring, so the container makes its own from the
# keyrings the base carries, and installs the keyring's package first where the
# mirror's is newer than the base's, so an old base trusts the keys the rest is
# signed by. pacman then upgrades the whole system as it installs, Arch taking
# no partial upgrade, its download sandbox off: rootless podman refuses its
# Landlock ruleset and its switch to the download user, and each package is
# still held to its signature.

set -euo pipefail

if (($# != 1)) || [[ ! -d "$1" ]]; then
    echo "setup.bash: takes the directory of the package lists" >&2
    exit 2
fi
lists="$(realpath -e "$1")"
packages=()

listed() {
    local list="$lists/$1.list"
    if [[ ! -f "$list" ]]; then
        echo "setup.bash: no package list $list" >&2
        exit 1
    fi
    mapfile -t packages < <(grep -v '^[[:space:]]*$' "$list")
    if ((${#packages[@]} == 0)); then
        echo "setup.bash: $list lists no package" >&2
        exit 1
    fi
}

if command -v dnf >/dev/null 2>&1; then
    listed fedora
    # Docs installed too: a package's license texts may be its docs, as Fedora's
    # xen-licenses keeps xen's, which the base's nodocs would leave out.
    dnf install -y --setopt=tsflags= "${packages[@]}"
    dnf clean all
elif command -v apt-get >/dev/null 2>&1; then
    listed ubuntu
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y "${packages[@]}"
    rm -rf /var/lib/apt/lists/*
elif command -v pacman >/dev/null 2>&1; then
    listed arch
    pacman-key --init
    pacman-key --populate
    pacman -Sy --noconfirm --disable-sandbox
    keyring="$(pacman -Si core/archlinux-keyring)"
    mirror="$(printf '%s\n' "$keyring" | sed -n 's/^Version *: //p')"
    installed="$(pacman -Q archlinux-keyring)"
    installed="${installed#archlinux-keyring }"
    if [[ -z "$mirror" || -z "$installed" ]]; then
        echo "setup.bash: archlinux-keyring's versions unread: mirror '$mirror', installed '$installed'" >&2
        exit 1
    fi
    newer="$(vercmp "$mirror" "$installed")"
    if ((newer > 0)); then
        pacman -S --noconfirm --disable-sandbox archlinux-keyring
    fi
    pacman -Su --noconfirm --needed --disable-sandbox "${packages[@]}"
    rm -rf /var/cache/pacman/pkg/*
else
    echo "setup.bash: the base has neither dnf, apt-get, nor pacman" >&2
    exit 1
fi
