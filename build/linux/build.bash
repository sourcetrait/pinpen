#!/usr/bin/env bash
# Pin Pen's pins built in its one-time container for the container's own
# architecture, and the pinpen package's input laid out as optzst's create
# reads it.
#
# Run by run.bash beside it: /src is Pin Pen, read-only; /work is the build's
# own; /out receives the package's input and build.nuon, the package's name,
# semver, OS, and arch. JOBS is make's jobs and LINKS the links meson runs at
# once.
#
# The package is pinpen, at VERSION's version, linking nothing out of its
# install dir: its own tar, pinpen, lays out ./PINPEN.md alone,
# pkg/optzst/PINPEN.md as written, which must name each pin's version, Pin
# Pen's licensing under doc/legal/ being the package's, which optzst keeps in
# package.tar; and each pin's tar holds the pin isolated in a directory of its
# own, qemu's ./qemu/.
#
# QEMU's source is pin/qemu, the submodule at its gitlink, copied into /work,
# and each series of patch/qemu/, a directory of patches, is applied over it in
# its name's order, its patches in theirs; meson fetches QEMU's subprojects at
# the revisions its wrap files pin. The base's family is its package manager's,
# as setup.bash picks it, and QEMU is configured with configure/common.list and
# the target's own, configure/<family>-<arch>.list, under /opt/pinpen/qemu, its
# install relocatable, its modules in lib/qemu/, built, installed into
# /work/install, and held to answering its VERSION. Its user-mode emulators are
# built again by configure/static.list, each installed as
# bin/qemu-<target>-static beside QEMU's qemu-binfmt-conf.sh.
#
# The tree carries in lib/ every library its programs and modules link, the
# whole dynamic closure, but glibc's own and the system's set: the GPU's stack
# and the audio servers' client libraries, which only QEMU's modules may link,
# so QEMU starts where they are absent. A library a carried one opens by name
# is carried with it: SDL3 for sdl2-compat, and NSS's softoken and freebl for
# libcacard's NSS. patchelf sets each run path: a program's $ORIGIN/../lib, a
# module's $ORIGIN/.., and a library's $ORIGIN. Each package a carried or
# statically linked library comes from lays its license texts in
# share/licenses/<package>/.
#
# Its tar, qemu, holds the tree as ./qemu/, with QEMU's COPYING and LICENSE and
# its copyright notice, the line its --version prints, as COPYRIGHT.txt under
# qemu/share/doc/qemu/; its licensing is qemu.package.toml,
# pkg/optzst/qemu.package.toml with the notice's [copyright], its year the
# notice's last.

set -euo pipefail

src=/src
prefix=/opt/pinpen/qemu
jobs="${JOBS:-4}"
links="${LINKS:-2}"
export LC_COLLATE=C

semver="$(tr -d '[:space:]' < "$src/VERSION")"
if [[ ! "$semver" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]]; then
    echo "build.bash: VERSION holds no version: '$semver'" >&2
    exit 1
fi
version="$(tr -d '[:space:]' < "$src/pin/qemu.ver")"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-rc[0-9]+)?$ ]]; then
    echo "build.bash: pin/qemu.ver holds no QEMU version: '$version'" >&2
    exit 1
fi
if ! grep -qF "QEMU $version," "$src/pkg/optzst/PINPEN.md"; then
    echo "build.bash: pkg/optzst/PINPEN.md names no QEMU $version, pin/qemu.ver's" >&2
    exit 1
fi
machine="$(uname -m)"
case "$machine" in
    x86_64) arch=x86-64 ;;
    aarch64) arch=aarch64 ;;
    riscv64) arch=riscv64 ;;
    *) echo "build.bash: no package for $machine" >&2; exit 1 ;;
esac
if command -v dnf >/dev/null 2>&1; then
    family=fedora
    libc_package=glibc
elif command -v apt-get >/dev/null 2>&1; then
    family=ubuntu
    libc_package=libc6
elif command -v pacman >/dev/null 2>&1; then
    family=arch
    libc_package=glibc
else
    echo "build.bash: the base has neither dnf, apt-get, nor pacman" >&2
    exit 1
fi
lists="$src/build/linux/configure"
for list in common "$family-$machine" static; do
    if [[ ! -f "$lists/$list.list" ]]; then
        echo "build.bash: no configure list $list.list for $family on $machine" >&2
        exit 1
    fi
done

if [[ ! -x "$src/pin/qemu/configure" ]]; then
    echo "build.bash: pin/qemu holds no QEMU source" >&2
    exit 1
fi
qemu=/work/qemu
cp -a "$src/pin/qemu" "$qemu"
echo "build.bash: QEMU's source copied from pin/qemu"

shopt -s nullglob
for series in "$src/patch/qemu/"*/; do
    patches=("$series"*.patch)
    if ((${#patches[@]} == 0)); then
        echo "build.bash: ${series%/} holds no patch" >&2
        exit 1
    fi
    for patch in "${patches[@]}"; do
        echo "build.bash: applying $(basename "$series")/$(basename "$patch")"
        patch --directory="$qemu" --strip=1 --forward --batch < "$patch"
    done
done
shopt -u nullglob

listed() {
    grep -v '^[[:space:]]*$' "$1"
}

is_elf() {
    [[ -f "$1" && "$(head -c 4 "$1" | od -An -tx1 | tr -d ' \n')" == 7f454c46 ]]
}

mapfile -t args < <(listed "$lists/common.list"; listed "$lists/$family-$machine.list")
mkdir /work/build
cd /work/build
"$qemu/configure" --prefix="$prefix" "${args[@]}" -Dbackend_max_links="$links"
make -j"$jobs"
make install DESTDIR=/work/install
installed="/work/install$prefix"

mapfile -t args < <(listed "$lists/static.list")
mkdir /work/build-static
cd /work/build-static
"$qemu/configure" --prefix="$prefix" "${args[@]}" -Dbackend_max_links="$links"
make -j"$jobs"
emulators=0
for file in /work/build-static/qemu-*; do
    is_elf "$file" && [[ -x "$file" ]] || continue
    if [[ "$(readelf -l "$file")" == *INTERP* ]]; then
        echo "build.bash: the static build's $(basename "$file") is not static" >&2
        exit 1
    fi
    install -m 0755 "$file" "$installed/bin/$(basename "$file")-static"
    emulators=$((emulators + 1))
done
if ((emulators == 0)); then
    echo "build.bash: the static build made no user-mode emulator" >&2
    exit 1
fi
install -m 0755 "$qemu/scripts/qemu-binfmt-conf.sh" "$installed/bin/qemu-binfmt-conf.sh"
echo "build.bash: $emulators static user-mode emulators"

expected="$(tr -d '[:space:]' < "$qemu/VERSION")"
mapfile -t said < <("$installed/bin/qemu-system-riscv64" --version)
if [[ "${said[0]:-}" != "QEMU emulator version $expected" ]]; then
    echo "build.bash: qemu-system-riscv64 --version answered '${said[0]:-}', not 'QEMU emulator version $expected'" >&2
    exit 1
fi
notice="${said[1]:-}"
pattern='^Copyright \(c\) [0-9]{4}-([0-9]{4}) ([^"\\]+)$'
if [[ ! "$notice" =~ $pattern ]]; then
    echo "build.bash: qemu-system-riscv64 --version gave no copyright notice: '$notice'" >&2
    exit 1
fi
year="${BASH_REMATCH[1]}"
owner="${BASH_REMATCH[2]}"
"$installed/bin/qemu-img" --version >/dev/null
echo "build.bash: QEMU $expected, pinned as $version, answers its version"

# The system's set: the GPU's stack and the audio servers' client libraries,
# whose drivers and plugins are the system's own. Only a module links one, but
# for vhost-user-gpu, whose whole work is the GPU's.
system_set='^lib(GL|EGL|GLX|GLdispatch|OpenGL|GLESv1_CM|GLESv2|gbm|glapi|drm(_[a-z0-9]+)?|pipewire-0\.3|jack)\.so(\.|$)'
gpu_programs=(libexec/vhost-user-gpu)

package_of() {
    local file out found
    file="$(realpath -e "$1")"
    case "$family" in
        fedora|arch)
            if [[ "$family" == fedora ]]; then
                out="$(rpm -qf --queryformat '%{NAME}\n' "$file")" || out=
            else
                out="$(pacman -Qqo "$file")" || out=
            fi
            if [[ -z "$out" ]]; then
                echo "build.bash: no package holds $1" >&2
                exit 1
            fi
            printf '%s\n' "${out%%$'\n'*}"
            ;;
        ubuntu)
            for found in "$file" "$1"; do
                if out="$(dpkg -S "$found" 2>/dev/null)"; then
                    # A diversion's lines come first; the owner's reads
                    # `package: path`, an architecture qualifier optional.
                    out="$(printf '%s\n' "$out" | grep -v '^diversion by ' | head -n 1 || true)"
                    if [[ -n "$out" ]]; then
                        printf '%s\n' "${out%%:*}"
                        return 0
                    fi
                fi
            done
            echo "build.bash: no package holds $1" >&2
            exit 1
            ;;
    esac
}

# The libraries a file links, `<soname> <path>` each, from the loader's own
# walk, into `links`.
links=()
linked() {
    local line name arrow path rest
    local -a lines
    links=()
    mapfile -t lines < <(ldd "$1")
    for line in "${lines[@]}"; do
        read -r name arrow path rest <<<"$line"
        if [[ "$arrow" == "=>" ]]; then
            if [[ "$path" == not ]]; then
                echo "build.bash: ${1#"$installed"/} links $name, which no library on the base is" >&2
                exit 1
            fi
            links+=("$name $path")
        elif [[ "$name" == /* ]]; then
            # The dynamic loader, which ldd names by its path alone and a
            # library may name among its NEEDED entries.
            links+=("$(basename "$name") $name")
        fi
    done
}

programs=()
for file in "$installed"/bin/* "$installed"/libexec/*; do
    is_elf "$file" || continue
    [[ "$(readelf -d "$file" 2>/dev/null || true)" == *'(NEEDED)'* ]] || continue
    programs+=("$file")
done
shopt -s nullglob
modules=("$installed"/lib/qemu/*.so)
shopt -u nullglob
if ((${#programs[@]} == 0 || ${#modules[@]} == 0)); then
    echo "build.bash: the install holds ${#programs[@]} programs and ${#modules[@]} modules" >&2
    exit 1
fi

for file in "${programs[@]}"; do
    relative="${file#"$installed"/}"
    [[ " ${gpu_programs[*]} " == *" $relative "* ]] && continue
    linked "$file"
    for pair in "${links[@]}"; do
        read -r name path <<<"$pair"
        if [[ "$name" =~ $system_set ]]; then
            echo "build.bash: $relative links $name, the system's own, which only a module may" >&2
            exit 1
        fi
    done
done

# A file's own NEEDED entries, one a line.
needed() {
    local line
    local -a lines
    mapfile -t lines < <(readelf -d "$1" 2>/dev/null || true)
    for line in "${lines[@]}"; do
        if [[ "$line" =~ \(NEEDED\).*\[(.+)\] ]]; then
            printf '%s\n' "${BASH_REMATCH[1]}"
        fi
    done
}

# `carried` maps a carried file's path under lib/ to the file it comes from.
# A file's libraries are walked down its own NEEDED entries, never into the
# system's set, whose own libraries are the system's beside it; `where` is the
# loader's path for each library the file walked from links.
declare -A carried=()
declare -A packages=()
declare -A where=()
walk() {
    local name path package
    local -a names
    mapfile -t names < <(needed "$1")
    for name in "${names[@]}"; do
        [[ "$name" =~ $system_set ]] && continue
        [[ -n "${carried[$name]:-}" ]] && continue
        path="${where[$name]:-}"
        if [[ -z "$path" ]]; then
            echo "build.bash: ${1#"$installed"/} needs $name, which the loader found nowhere" >&2
            exit 1
        fi
        package="$(package_of "$path")"
        [[ "$package" == "$libc_package" ]] && continue
        carried["$name"]="$(realpath -e "$path")"
        packages["$package"]=1
        walk "$path"
    done
}
carry() {
    local pair name path
    linked "$1"
    where=()
    for pair in "${links[@]}"; do
        read -r name path <<<"$pair"
        where["$name"]="$path"
    done
    walk "$1"
}
for file in "${programs[@]}" "${modules[@]}"; do
    carry "$file"
done

# A library a carried one opens by name, which no NEEDED entry names, carried
# under lib/ at the place beside the opener it is found in.
opened() {
    local path="$1" place="$2" key
    key="${place:+$place/}$(basename "$path")"
    if [[ -z "${carried[$key]:-}" ]]; then
        carried["$key"]="$(realpath -e "$path")"
        packages["$(package_of "$path")"]=1
    fi
    carry "$path"
}
if [[ -n "${carried[libSDL2-2.0.so.0]:-}" ]] && grep -qaF 'libSDL3.so.0' "${carried[libSDL2-2.0.so.0]}"; then
    mapfile -t found < <(ldconfig -p | sed -n 's/^[[:space:]]*libSDL3\.so\.0 (.*) => //p')
    if ((${#found[@]} == 0)); then
        echo "build.bash: sdl2-compat opens libSDL3.so.0, which the base lacks" >&2
        exit 1
    fi
    opened "${found[0]}" ""
fi
if [[ -n "${carried[libnss3.so]:-}" ]]; then
    nss="$(dirname "${carried[libnss3.so]}")"
    for place in "" nss; do
        for name in libsoftokn3.so libfreeblpriv3.so libfreebl3.so; do
            if [[ -f "$nss/${place:+$place/}$name" ]]; then
                opened "$nss/${place:+$place/}$name" "$place"
            fi
        done
    done
    if [[ -z "${carried[libsoftokn3.so]:-}${carried[nss/libsoftokn3.so]:-}" ]]; then
        echo "build.bash: libcacard's NSS opens libsoftokn3.so, which the base lacks beside it" >&2
        exit 1
    fi
fi

for key in "${!carried[@]}"; do
    install -D -m 0755 "${carried[$key]}" "$installed/lib/$key"
    if [[ "$key" == *.so && -f "${carried[$key]%.so}.chk" ]]; then
        install -D -m 0644 "${carried[$key]%.so}.chk" "$installed/lib/${key%.so}.chk"
    fi
done
for file in "${programs[@]}"; do
    patchelf --set-rpath '$ORIGIN/../lib' "$file"
done
for file in "${modules[@]}"; do
    patchelf --set-rpath '$ORIGIN/..' "$file"
done
for key in "${!carried[@]}"; do
    if [[ "$key" == */* ]]; then
        patchelf --set-rpath '$ORIGIN:$ORIGIN/..' "$installed/lib/$key"
    else
        patchelf --set-rpath '$ORIGIN' "$installed/lib/$key"
    fi
done

# Each program's, module's, and carried library's own NEEDED entries now come
# from the tree, but glibc's and the system's set; each carried library being
# held too, the whole carried closure is.
checked=("${programs[@]}" "${modules[@]}")
for key in "${!carried[@]}"; do
    checked+=("$installed/lib/$key")
done
# The loader names a library by the run path it took, $ORIGIN's `bin/../lib`
# among them, so each path is resolved before it is held to the tree.
tree_lib="$(realpath -e "$installed/lib")"
for file in "${checked[@]}"; do
    linked "$file"
    where=()
    for pair in "${links[@]}"; do
        read -r name path <<<"$pair"
        where["$name"]="$path"
    done
    mapfile -t names < <(needed "$file")
    for name in "${names[@]}"; do
        [[ "$name" =~ $system_set ]] && continue
        path="${where[$name]:-}"
        if [[ -z "$path" ]]; then
            echo "build.bash: ${file#"$installed"/} needs $name, which the loader found nowhere" >&2
            exit 1
        fi
        path="$(realpath -e "$path")"
        [[ "$path" == "$tree_lib/"* ]] && continue
        if [[ "$(package_of "$path")" != "$libc_package" ]]; then
            echo "build.bash: ${file#"$installed"/} takes $name from $path, outside the tree" >&2
            exit 1
        fi
    done
done
echo "build.bash: ${#carried[@]} libraries carried from ${#packages[@]} packages"

# The static emulators link glibc, GLib, PCRE2, and zlib in.
for archive in libc.a libglib-2.0.a libpcre2-8.a libz.a; do
    path="$(gcc -print-file-name="$archive")"
    if [[ "$path" == "$archive" ]]; then
        echo "build.bash: the static build's $archive is not on the base" >&2
        exit 1
    fi
    packages["$(package_of "$path")"]=1
done

# A Fedora source package's upstream license texts: the package fetched from
# the source repositories, each tarball in it unpacked, and the files whose
# names hold copying, license, copyright, or notice at a tarball's top two
# levels, or under a LICENSES directory, printed by path.
source_licenses() {
    local srpm="$1" name dir tarball
    name="${srpm%.src.rpm}"
    name="${name%-*}"
    name="${name%-*}"
    dir="/work/sources/$name"
    if [[ ! -d "$dir" ]]; then
        mkdir -p "$dir/srpm" "$dir/tree"
        if ! dnf download --source --enablerepo='*-source' --destdir "$dir/srpm" "$name" >&2; then
            echo "build.bash: no source package for $name from the source repositories" >&2
            return 1
        fi
        # No owner is kept: the archives' owners are, outside the container,
        # IDs its user can't remove.
        (cd "$dir/tree" && rpm2cpio "$dir/srpm/"*.src.rpm | cpio -idm --quiet --no-preserve-owner) >&2
        for tarball in "$dir/tree/"*.tar*; do
            [[ -f "$tarball" ]] || continue
            tar --no-same-owner -xf "$tarball" -C "$dir/tree" >&2 || true
        done
    fi
    find "$dir/tree" -mindepth 1 -maxdepth 3 -type f \
        \( -iname '*copying*' -o -iname '*licen[cs]e*' -o -iname '*copyright*' -o -iname '*notice*' \) \
        ! -name '*.spec' ! -name '*.patch' ! -name '*.[ch]' ! -name '*.cc' ! -name '*.cpp' \
        ! -name '*.py' ! -name '*.rs' ! -name '*.go' ! -name '*.js' ! -name '*.sh' ! -name '*.pl' \
        ! -name '*.m4' ! -name '*.am' ! -name '*.in' | sort
    find "$dir/tree" -type f -path '*/LICENSES/*' | sort
}

# The paths on its input that are there: a package installed in the base
# before its docs were wanted lists texts the base's nodocs left out.
existing() {
    local p
    while IFS= read -r p; do
        if [[ "$p" == /* && -e "$p" ]]; then
            printf '%s\n' "$p"
        fi
    done
    return 0
}

license_texts() {
    local package="$1" sibling srpm
    case "$family" in
        fedora)
            local own found docs
            own="$(rpm -qL "$package" | existing)"
            if [[ -n "$own" ]]; then
                printf '%s\n' "$own"
                return 0
            fi
            srpm="$(rpm -q --queryformat '%{SOURCERPM}' "$package")"
            local -a siblings
            mapfile -t siblings < <(rpm -qa --queryformat '%{NAME} %{SOURCERPM}\n' | while read -r name from; do
                [[ "$from" == "$srpm" ]] && echo "$name"
            done)
            # Each pipeline that may match nothing ends `|| true`: under
            # pipefail its status would end the function, errexit being on.
            found="$(for sibling in "${siblings[@]}"; do rpm -qL "$sibling" | existing || true; done)"
            if [[ -n "$found" ]]; then
                printf '%s\n' "$found"
                return 0
            fi
            # Older packaging keeps its license texts among its docs.
            docs="$(for sibling in "${siblings[@]}"; do
                rpm -qd "$sibling" | grep -iE '/[^/]*(copying|licen[cs]e|copyright|notice)[^/]*$' | existing || true
            done)"
            if [[ -n "$docs" ]]; then
                printf '%s\n' "$docs"
                return 0
            fi
            # A package that ships no license text, libbpf's among them, or
            # whose texts the base left out: its upstream source's, from its
            # source package's tarballs.
            source_licenses "$srpm"
            ;;
        ubuntu)
            if [[ -f "/usr/share/doc/$package/copyright" ]]; then
                echo "/usr/share/doc/$package/copyright"
            fi
            ;;
        arch)
            pacman -Qql "$package" | grep '^/usr/share/licenses/.*[^/]$' || true
            local field id
            field="$(pacman -Qi "$package" | sed -n 's/^Licenses *: //p')"
            for id in $field; do
                id="${id//[()]/}"
                [[ "$id" == AND || "$id" == OR || "$id" == WITH ]] && continue
                if [[ -f "/usr/share/licenses/spdx/$id.txt" ]]; then
                    echo "/usr/share/licenses/spdx/$id.txt"
                fi
            done
            ;;
    esac
}
licenses="$installed/share/licenses"
for package in "${!packages[@]}"; do
    mapfile -t texts < <(license_texts "$package" | sort -u)
    if ((${#texts[@]} == 0)); then
        echo "build.bash: $package, which a carried or static library comes from, carries no license text" >&2
        exit 1
    fi
    mkdir -p "$licenses/$package"
    for text in "${texts[@]}"; do
        install -m 0644 "$(realpath -e "$text")" "$licenses/$package/$(basename "$text")"
    done
done
echo "build.bash: the license texts of ${#packages[@]} packages laid out"

input=/out/input
rm -rf "$input" /out/build.nuon
mkdir -p "$input/package"

own="$input/tar/pinpen"
install -D -m 0644 "$src/pkg/optzst/PINPEN.md" "$own/PINPEN.md"
for file in LICENSE-AGPL-3.txt DEED-AGPL-3.txt COPYRIGHT.txt; do
    install -D -m 0644 "$src/$file" "$own/doc/legal/$file"
done

tar_root="$input/tar/qemu"
tree="$tar_root/qemu"
mkdir -p "$tree"
cp -a "$installed/." "$tree/"
legal="$tree/share/doc/qemu"
install -D -m 0644 "$qemu/COPYING" "$legal/COPYING"
install -D -m 0644 "$qemu/LICENSE" "$legal/LICENSE"
printf '%s\n' "$notice" > "$legal/COPYRIGHT.txt"

# optzst takes files at 0755 or 0644, directories, and links at or below their
# own directories.
find "$tar_root" -type d -exec chmod 0755 {} +
find "$tar_root" -type f -perm /111 -exec chmod 0755 {} +
find "$tar_root" -type f ! -perm /111 -exec chmod 0644 {} +
while IFS= read -r -d '' link; do
    target="$(readlink "$link")"
    if [[ "$target" == /* || "$target" == *..* ]]; then
        echo "build.bash: the install holds a link optzst refuses: ${link#"$tree"/} -> $target" >&2
        exit 1
    fi
done < <(find "$tree" -type l -print0)

{
    printf 'name = "pinpen"\nversion = "%s"\n' "$semver"
    cat "$src/pkg/optzst/package.toml"
    printf '\n[[tar]]\nfilename = "pinpen.tar"\n'
    printf '\n[[tar]]\nfilename = "qemu.tar"\n'
} > "$input/package/package.toml"
{
    cat "$src/pkg/optzst/qemu.package.toml"
    printf '\n[copyright]\nyear = %s\nowner = "%s"\nsource = "qemu.tar:qemu/share/doc/qemu/COPYRIGHT.txt"\n' "$year" "$owner"
} > "$input/package/qemu.package.toml"
printf 'platform = "linux"\narch = "%s"\n' "$arch" > "$input/package/target.toml"
printf '{name: pinpen, semver: "%s", os: linux, arch: "%s"}\n' "$semver" "$arch" > /out/build.nuon
echo "build.bash: pinpen $semver's input laid out for linux $arch, QEMU $version in it"
