#!/usr/bin/env bash
# Pin Pen's package input for a Linux target of a release pipeline: built by
# linux/run.bash, whose arguments it takes, and left in --out as pinpen.tar, the
# input and build.nuon.

set -euo pipefail

here="$(dirname "$(realpath -e "${BASH_SOURCE[0]}")")"
out=
words=("$@")
while (($#)); do
    if [[ "$1" == --out ]]; then
        out="$2"
    fi
    shift
done
[[ -n "$out" ]] || { echo "linux.bash: needs --out" >&2; exit 2; }

bash "$here/linux/run.bash" "${words[@]}"
tar -C "$out" -cf "$out/pinpen.tar" input build.nuon
