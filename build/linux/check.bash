#!/usr/bin/env bash
# A built QEMU tree held to running in a container of its base, none of QEMU's
# packages in it.
#
# Usage: `bash check.bash <tree> <bare|system>`, the tree QEMU's installed
# ./qemu/, read-only.
#
# bare, on the base alone: each program finds every library it links, but
# vhost-user-gpu the system's set, the GPU's stack and the audio servers'
# client libraries; each module finds every library but those of the system's
# set; each system emulator, tool, and helper answers its version; OpenSBI
# boots under TCG from the tree's own firmware; and the user-mode emulators,
# static and dynamic, run the base's own /bin/true.
#
# system, on the base given the system's set from check/: each module finds
# every library it links, and QEMU loads every display, device, audio, and
# chardev module.

set -euo pipefail

if (($# != 2)) || [[ ! -d "$1" ]] || [[ "$2" != bare && "$2" != system ]]; then
    echo "check.bash: takes the tree and bare or system" >&2
    exit 2
fi
tree="$(realpath -e "$1")"
mode="$2"
system_set='^lib(GL|EGL|GLX|GLdispatch|OpenGL|GLESv1_CM|GLESv2|gbm|glapi|drm(_[a-z0-9]+)?|pipewire-0\.3|jack)\.so(\.|$)'
gpu_programs=" libexec/vhost-user-gpu "
failed=0

fail() {
    echo "check.bash: $*" >&2
    failed=1
}

is_elf() {
    [[ -f "$1" && "$(head -c 4 "$1" | od -An -tx1 | tr -d ' \n')" == 7f454c46 ]]
}

# The libraries a file links that the loader finds nowhere, into `lost`.
lost=()
missing() {
    local line name arrow path rest
    local -a lines
    lost=()
    mapfile -t lines < <(ldd "$1" 2>&1 || true)
    for line in "${lines[@]}"; do
        read -r name arrow path rest <<<"$line"
        if [[ "$arrow" == "=>" && "$path" == not ]]; then
            lost+=("$name")
        fi
    done
}

shopt -s nullglob
for file in "$tree"/bin/* "$tree"/libexec/*; do
    is_elf "$file" || continue
    relative="${file#"$tree"/}"
    missing "$file"
    for name in "${lost[@]}"; do
        if [[ "$gpu_programs" == *" $relative "* && "$name" =~ $system_set ]]; then
            continue
        fi
        fail "$relative lacks $name"
    done
done
modules=("$tree"/lib/qemu/*.so)
if ((${#modules[@]} == 0)); then
    fail "the tree holds no module"
fi
for file in "${modules[@]}"; do
    missing "$file"
    for name in "${lost[@]}"; do
        if [[ "$mode" == bare && "$name" =~ $system_set ]]; then
            continue
        fi
        fail "${file#"$tree"/} lacks $name"
    done
done
shopt -u nullglob
if ((failed)); then
    exit 1
fi
echo "check.bash: every library found ($mode)"

if [[ "$mode" == bare ]]; then
    for file in "$tree"/bin/qemu-system-* "$tree"/bin/qemu-img "$tree"/bin/qemu-io \
        "$tree"/bin/qemu-nbd "$tree"/bin/qemu-storage-daemon "$tree"/bin/qemu-ga \
        "$tree"/bin/qemu-pr-helper; do
        if ! "$file" --version >/dev/null 2>&1; then
            fail "${file#"$tree"/} answers no version"
        fi
    done
    boot="$(timeout 30 "$tree/bin/qemu-system-riscv64" -M virt -m 256M -bios default \
        -display none -serial stdio -monitor none </dev/null 2>&1 || true)"
    if [[ "$boot" != *'OpenSBI v'* ]]; then
        fail "OpenSBI did not boot under TCG: ${boot:0:400}"
    fi
    machine="$(uname -m)"
    for emulator in "qemu-$machine" "qemu-$machine-static"; do
        if ! "$tree/bin/$emulator" /bin/true; then
            fail "$emulator did not run /bin/true"
        fi
    done
else
    for asked in '-display help' '-device help' '-audiodev help' '-chardev help'; do
        # shellcheck disable=SC2086
        said="$("$tree/bin/qemu-system-x86_64" $asked 2>&1 || true)"
        if [[ "$said" == *'Failed to open module'* || "$said" == *'failed to load module'* ]]; then
            fail "qemu-system-x86_64 $asked could not load a module: $(grep -i 'module' <<<"$said" | head -n 5)"
        fi
    done
fi
if ((failed)); then
    exit 1
fi
echo "check.bash: the tree runs on its base ($mode)"
