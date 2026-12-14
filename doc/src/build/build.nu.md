# build.nu

Pin Pen's build, one nushell script whose parts are its entry points.

## The machine's side

`linux` runs on the machine a Linux target is for, for that machine's own
architecture. It builds a one-time image from `build/linux/Containerfile` on
`--base`, the target's distribution, runs `linux build` in it with Pin Pen
read-only at `/src`, a work directory beside `--out` at `/work`, and `--out`
at `/out`, then holds the built tree to running in a container of the bare
base and in one given the system's set, by `linux check`. Its result is
`pinpen.tar` in `--out`, the input and `build.nuon`.

The containers take the machine's own nu, the one running `linux`, mounted
read-only at `/usr/local/bin/nu`: the base needs nothing more than the
libraries every distribution carries, and the image keeps no copy.

After an error or an interrupt, as after a pass, `linux` removes its image,
the base where it pulled it or the one a newer pull left untagged, and its work
directory; a file the container made under an ID of its own goes from inside
podman's user namespace. A TERM or a HUP ends nu at once, so after a killed
run `clean` removes the one-time images and the work directories beside the
out it is given.

## The build

`linux setup` installs a family's list by the base's package manager, dnf for
Fedora's, apt-get for Debian's, pacman for Arch's. Fedora's installs docs too,
since a package's license texts may be its docs. An Arch base ships no pacman
keyring, so the container makes its own, installs the keyring's package first
where the mirror's is newer, and upgrades the whole system as it installs,
Arch taking no partial upgrade; pacman's download sandbox is off, rootless
podman refusing its Landlock ruleset and its switch of user, and each package
is still held to its signature.

`linux build` copies `pin/qemu` into the work, the stage being read-only,
holds its `VERSION` to `pin/qemu.ver` by QEMU's numbering, so a submodule
holding another version than the pin's stops the build: a release's VERSION
is its own, and candidate N of x.y.0 holds x.(y-1).(90+N), of x.0.0
(x-1).2.(90+N), QEMU making three releases a year. Two commits of one VERSION
are alike to it; the commit is the staging's, at the gitlink. It applies each
series of `patch/qemu/`, a directory of patches, in its name's order. QEMU is
configured with
`configure/common.list` and the target's own `configure/<family>-<arch>.list`
under `/opt/pinpen/qemu`, its install relocatable, its modules in
`lib/qemu/`, and installed into the work, held to its SystemTap tracing,
`bin/qemu-trace-stap` and each `qemu-system-*`'s three tapsets, which QEMU's
build leaves out where it finds no `stap`. Its user-mode emulators are built
again by `configure/static.list`, each installed as
`bin/qemu-<target>-static` beside `qemu-binfmt-conf.sh`, which registers
them given `--qemu-path` and `--qemu-suffix -static`, its own defaults being
`/usr/local/bin` and no suffix.

The tree carries in `lib/` every library its programs and modules link, the
whole dynamic closure, but glibc's own and the system's set: the GPU's stack
and the audio servers' client libraries, whose drivers and plugins are the
system's own. Only a module may link one, but `vhost-user-gpu`, whose whole
work is the GPU's, so QEMU starts where they are absent. A file's libraries
are walked down its own NEEDED entries by the paths the loader's walk from the
file gave, never into the system's set, whose own libraries are the system's.
A library a carried one opens by name is carried with it: SDL3 for
sdl2-compat, NSS's softoken and freebl for libcacard, and libvdeplug's plugins
in `lib/vdeplug/`, since libvdeplug looks for them in its own directory's
`vdeplug/`. patchelf sets each run path, a program's `$ORIGIN/../lib`, a
module's `$ORIGIN/..`, and a library's `$ORIGIN`, and every file's NEEDED
entries are then held to the tree.

Each package a carried or statically linked library comes from lays its
license texts in `share/licenses/<package>/`. A Fedora package's are its own,
then those of its source package's other packages, then their docs named for a
license, then its upstream source's, from its source package's tarballs, as
libbpf, which ships none, needs.

An Arch package's are its files under `/usr/share/licenses/`, its docs named
for a license, as lzo's `COPYING`, and the SPDX texts of the identifiers its
license field names; a legacy identifier, a bare `GPL`, names no text. Where
these find none, its upstream source's: Arch builds each package from its
packaging repository's PKGBUILD, whose `.SRCINFO` lists the sources already
expanded, so the repository, named by the package's base, is read at the tag
of the version installed, the epoch's colon a dash in a tag, and the RISC-V
port, which adds a fraction to a rebuild's release, is read at the tag without
it. Each source is fetched and unpacked as makepkg would: a URL by curl, an
archive by bsdtar, a git source cloned at its tag or commit, its `?signed`,
makepkg's call to verify the ref, dropped from the fragment as from the URL. A
source upstream fails to give, a git host gone among the causes, comes from
Arch's source tarball, `makepkg --allsource`'s, which holds each fetched source
and a git source's bare copy. The tree is read as a Fedora source package's
is, one helper for both: the files named for a license at its top three
levels, code that only mentions one left out, and every file under a
`LICENSES` directory. No tag, a source neither gives, or no text stops the
build, naming the package.

## The input

The input is laid out as optzst's create reads it: `tar/pinpen/`,
`PINPEN.md` as written, which must name `pin/qemu.ver`'s version, with Pin
Pen's licensing under `doc/legal/`; `tar/qemu/qemu/`, the installed tree, with
QEMU's `COPYING` and `LICENSE` and its copyright notice, the line its
`--version` prints, under `share/doc/qemu/`, and the firmware's licenses,
which QEMU's LICENSE leaves to its `pc-bios/README`, as that README and EDK2's
`edk2-licenses.txt` under `share/doc/qemu/pc-bios/`; and `package/`,
`package.toml` and `qemu.package.toml` from `pkg/optzst/` and `target.toml`.
optzst takes files at 0755 or 0644, directories, and links at or below their
own directories, so the modes are set and any other link refused. QEMU's
programs name no fixed path: QEMU rebases every directory it was configured
with onto its binary's own location, the firmware and vhost-user descriptors,
whose formats name absolute paths, are left out, and `patch/qemu/01-tapsets/`
makes the SystemTap tapsets name no binary and `qemu-trace-stap` give its
copies bound to its binary ahead of a system QEMU's tapsets.

## The checks

`linux check` runs in a container of the base, none of QEMU's packages in it.
`bare`, on the base alone: each program finds every library it links, but
`vhost-user-gpu` the system's set; each module finds every library but those
of the system's set; each system emulator, tool, and helper answers its
version; OpenSBI boots under TCG from the tree's own firmware; and the
user-mode emulators, static and dynamic, run the base's own `/bin/true`.
`system`, given `check/<family>.list`, the system's set, first: each module
finds every library it links, and QEMU loads every module but the block
modules, which only a drive's use loads. `qemu-system-x86_64` runs its
`-display`, `-audiodev`, and `-chardev help` and every system emulator its
`-device help`, a module bound to a target loading only in that target's
emulator, each under `LD_DEBUG=files`. A help exits 0 after a module fails to
load, so a run fails on a non-zero exit or on QEMU's `failed to open module`,
`failed to initialize module`, or `error trying to access`, and every such
module must show as initialized, `calling init`, in some run.
