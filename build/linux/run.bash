#!/usr/bin/env bash
# Pin Pen's package input for a Linux target, built on this machine in a
# one-time podman container on the target's distribution, for the machine's own
# architecture.
#
# Usage: `bash run.bash --sources <dir> --out <dir> --base <image> [--jobs <n>]
# [--links <n>]`, on the machine the build is for.
#
# `--sources` is Pin Pen, whose root is its project. The image is built from
# this directory's Containerfile on `--base`, the target's distribution, and
# runs build.bash with Pin Pen read-only, which leaves the package's input in
# `<out>/input` and its build record in `<out>/build.nuon`. `--jobs` is make's
# jobs and `--links` the links meson runs at once, link-time optimization
# taking memory a link. The built tree is then held by check.bash to running in
# a bare container of the base, and in one given check/'s list of the system's
# own libraries. The image, the base when this run pulled it, and the build's
# work directory beside `--out` are removed afterwards, whatever the outcome.
# The last line is the input's path.

set -euo pipefail

jobs=4
links=2
base=
sources=
out=

while (($#)); do
    case "$1" in
        --sources) sources="$2"; shift 2 ;;
        --out) out="$2"; shift 2 ;;
        --base) base="$2"; shift 2 ;;
        --jobs) jobs="$2"; shift 2 ;;
        --links) links="$2"; shift 2 ;;
        *) echo "run.bash: unknown argument: $1" >&2; exit 2 ;;
    esac
done
if [[ -z "$sources" || -z "$out" || -z "$base" ]]; then
    echo "run.bash: needs --sources, --out, and --base" >&2
    exit 2
fi
if [[ ! "$jobs" =~ ^[1-9][0-9]*$ || ! "$links" =~ ^[1-9][0-9]*$ ]]; then
    echo "run.bash: --jobs and --links take a count: '$jobs', '$links'" >&2
    exit 2
fi
sources="$(realpath -e "$sources")"
for needed in VERSION LICENSE-AGPL-3.txt DEED-AGPL-3.txt COPYRIGHT.txt pin/qemu.ver pin/qemu/configure \
    build/linux/build.bash build/linux/check.bash build/linux/setup.bash build/linux/configure/common.list \
    pkg/optzst/PINPEN.md pkg/optzst/package.toml pkg/optzst/qemu.package.toml; do
    if [[ ! -f "$sources/$needed" ]]; then
        echo "run.bash: no $needed in $sources" >&2
        exit 1
    fi
done
mkdir -p "$out"
out="$(realpath -e "$out")"

context="$(dirname "$(realpath -e "${BASH_SOURCE[0]}")")"
stamp="$(date -u +%Y%m%d%H%M%S)"
image="localhost/pinpen-build:$stamp"
work="$(dirname "$out")/.pinpen-build-$stamp"
pulled=false
if ! podman image exists "$base"; then
    pulled=true
fi
# The base's image as it stands, so a newer one the build pulls leaves no older one untagged.
earlier="$(podman image inspect --format '{{.Id}}' "$base" 2>/dev/null || true)"
mkdir "$work"

cleanup() {
    podman rmi --force "$image" >/dev/null 2>&1 || true
    if [[ "$pulled" == true ]]; then
        podman rmi "$base" >/dev/null 2>&1 || true
    elif [[ -n "$earlier" && "$(podman image inspect --format '{{.Id}}' "$base" 2>/dev/null || true)" != "$earlier" ]]; then
        # Only an image no tag names any more goes, so one a user tagged as well stays.
        if [[ "$(podman image inspect --format '{{len .RepoTags}}' "$earlier" 2>/dev/null || true)" == 0 ]]; then
            podman rmi "$earlier" >/dev/null 2>&1 || true
        fi
    fi
    # A file the container made under an ID of its own goes from inside the
    # user namespace.
    rm -rf "$work" 2>/dev/null || podman unshare rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

podman build --pull=newer --layers=false --force-rm --tag "$image" --file "$context/Containerfile" \
    --build-arg "BASE=$base" "$context"
podman run --rm --init --env "JOBS=$jobs" --env "LINKS=$links" \
    --volume "$sources:/src:ro,Z" --volume "$work:/work:Z" --volume "$out:/out:Z" \
    "$image" bash /src/build/linux/build.bash

if [[ ! -d "$out/input" || ! -f "$out/build.nuon" ]]; then
    echo "run.bash: the build left no input or no build.nuon in $out" >&2
    exit 1
fi

tree="$out/input/tar/qemu/qemu"
podman run --rm --init --volume "$sources:/src:ro,Z" --volume "$tree:/opt/pinpen/qemu:ro,Z" \
    "$base" bash /src/build/linux/check.bash /opt/pinpen/qemu bare
podman run --rm --init --volume "$sources:/src:ro,Z" --volume "$tree:/opt/pinpen/qemu:ro,Z" \
    "$base" bash -c 'bash /src/build/linux/setup.bash /src/build/linux/check && bash /src/build/linux/check.bash /opt/pinpen/qemu system'
echo "$out/input"
