# build.nu

Pin Pen's build, one nushell script whose parts are its entry points.

## The machine's side

`linux` runs on the machine a Linux target is for, for that machine's own
architecture. It builds a one-time image from `build/linux/Containerfile` on
`--base`, the target's distribution, runs `linux build` in it with Pin Pen
read-only at `/src`, a work directory beside `--out` at `/work`, and `--out`
at `/out`, then holds the built tree to running in a container of the base
given the system's packages `INSTALL.md` names, by `linux check`. Its result
is `pinpen.tar` in `--out`, the input and `build.nuon`.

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
Fedora's, apt-get for Debian's, pacman for Arch's. An Arch base ships no
pacman keyring, so the container makes its own, installs the keyring's
package first where the mirror's is newer, and upgrades the whole system as it
installs, Arch taking no partial upgrade; pacman's download sandbox is off,
rootless podman refusing its Landlock ruleset and its switch of user, and each
package is still held to its signature.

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
`lib/qemu/`, and no manual built, and installed into the work, held to its
SystemTap tracing, `bin/qemu-trace-stap` and each `qemu-system-*`'s three
tapsets, which QEMU's build leaves out where it finds no `stap`. Its user-mode
emulators are built again by `configure/static.list`, each installed as
`bin/qemu-<target>-static` beside `qemu-binfmt-conf.sh`, which registers them
given `--qemu-path` and `--qemu-suffix -static`, its own defaults being
`/usr/local/bin` and no suffix.

QEMU's programs and modules link the system's own libraries, as a
distribution's QEMU package does, and the tree carries none of them: each
variant's `INSTALL.md` names the packages holding them on its distribution,
and `check/<family>.list` names the same packages for the check.

## The deps

A library a feature needs that a target's base packages none of is a dep, a
submodule under `dep/` at its tag, named in the target's
`deps/<family>-<arch>.list`. `linux build` copies each from its submodule into
the work and builds it, in the list's order, into one staging prefix,
`/work/dep`, by the build its tree holds: a `CMakeLists.txt` by cmake, the
prefix its install prefix and its prefix path, its compiler and linker given
the prefix's `include`, `lib64`, and `lib`, and its run path
`$ORIGIN:$ORIGIN/..`, so a plugin in a directory of `lib/` finds the libraries
beside that directory; a `meson.build` by meson with its C FFI and
`--libdir=lib`; and igvm's `igvm_c/Makefile` by make with `PREFIX`, cargo
given the build's jobs. A Rust dep whose tag holds no `Cargo.lock` takes Pin
Pen's, `dep/<name>.Cargo.lock`, copied in as its workspace's lock, and igvm's
Makefile runs cargo `--locked`, so the build takes exactly the crates the lock
names or stops; rutabaga_gfx's meson wraps name each crate's version and hash
themselves. QEMU's configure takes the prefix's pkg-config directories and,
for vdeplug4, which ships no pkg-config file, the prefix's `include` and
libraries; the family's configure list links every program and module with
the run path `$ORIGIN/../lib:$ORIGIN/..`, so a program in `bin/` and a module
in `lib/qemu/` find a dep's libraries in `lib/`. Until the dep tars are laid
out, the version check runs the install with the prefix's libraries on
`LD_LIBRARY_PATH`.

A snapshot of the prefix before and after each dep's install records what it
added. Its tar, `qemu-<dep>.tar`, named as optzst names a package, the dep's
`_` written `-`, as `qemu-rutabaga-gfx.tar`, lays over `qemu.tar`'s
`./qemu/lib/` the shared objects the package loads from it: the sonames QEMU's
programs and modules and the deps' plugins name in their NEEDED entries,
followed through the deps' own to a fixed point, each linked straight to its
file, as optzst takes a link only to a file of its own tar, and each plugin
directory whole, which its library opens by name. The prefix's `lib64/`,
`lib/`, and `lib/x86_64-linux-gnu/` fold into one `lib/`; development links,
headers, pkg-config files, archives, programs, and libraries nothing loads are
left out. A dep's license text comes from its submodule into its tar under
`share/doc/<dep>/`, the source its `<tar>.package.toml` names, which optzst
keeps in `package.tar` and lays out nowhere.

## The firmware

QEMU's install lays the firmware images of the projects under its `roms/` in
`share/qemu/`, each project's under its own license, so each project takes a
tar of its own, `qemu-<project>.tar`, named as optzst names a package. Its
images, as `build/linux/firmware/<tar>.list` names them a line each under
`share/qemu/`, move out of `qemu.tar`'s tree to the same path in its own.
`qemu.list` names what stays in `qemu.tar`, QEMU's own images and data, a line
naming a file or a directory whole. Every file under `share/qemu/` must be
held by one line of one list, and every listed path must be there, so a repin
that adds, drops, or renames an image stops the build until the lists follow
it. Each firmware tar's license text, its project's top-level license file at
QEMU's gitlink, is checked in under the variant's `<tar>/`, beside its
`<tar>.package.toml`, and goes into the tar under `share/doc/<name>/`, the
source its toml names, which optzst keeps in `package.tar` and lays out
nowhere.

One image is Pin Pen's own build: OpenSBI with its boot prints off, for a
supervisor kernel's TCG line whose UART must carry the kernel's lines alone.
`pin/opensbi` pins OpenSBI at the commit QEMU's `roms/opensbi` records, a
submodule of Pin Pen's own since a release stages a project's submodules and
none of theirs, so a repin of QEMU moves it too; `pin/opensbi.ver` names its
version, which the build holds to `include/sbi/sbi_version.h`'s major and
minor. `build-opensbi` copies it into the work and builds, into a fresh
output directory, `O=`, outside the copy, the generic platform's fw_dynamic
with `FW_OPTIONS=0x1`: a `build/` that a make in the checkout's submodule
left, which git ignores, would otherwise come with the copy, and make, which
tracks files and not flags, would keep its banner-printing objects. The option
sets OpenSBI's
no-boot-prints option whatever QEMU's fw_dynamic record passes, natively on
riscv64 and by `riscv64-linux-gnu-` elsewhere, whose compiler the family's
package list names. It lands as
`share/qemu/opensbi-riscv64-generic-fw_dynamic-quiet.bin`, which
`qemu-opensbi.list` names, in OpenSBI's tar under OpenSBI's license.

## The input

The input is laid out as optzst's create reads it, from the variant's files
Pin Pen checks in, `pkg/optzst/<family>/` for the family its base gives, each
copied as written, so what that directory's `package.toml` declares is what the
package holds. `pkg/optzst/linux/` holds each file in its generic form, and a
family's directory holds every file its package takes: a link back to linux's
where the file is verbatim, otherwise its own version, altered or new, its
`INSTALL.md` always its own. The `package.toml` must name `pinpen`, hold
`VERSION`'s version, and declare the tars the build lays out, `pinpen.tar`,
`qemu.tar`, each firmware tar in name order, and a `qemu-<dep>.tar` a dep the
target's list names, in its order; `qemu.package.toml`'s `[copyright]` and
`qemu/COPYRIGHT.txt` must be the notice QEMU's `--version` prints. Each tar
sourced apart from Pin Pen names its project in its toml, its name, version,
title, author, and summary. A pin's or a dep's tar's `version` must be the
semver of its `.ver`, a two-part one given its `.0`; a firmware tar's is its
project's release tag at QEMU's gitlink, or `0.0.0+<commit>` where no tag names
it, kept with its list.

`tar/pinpen/` holds `PINPEN.md` as written, which must name `pin/qemu.ver`'s
version, with Pin Pen's licensing under `doc/legal/` and the variant's
`INSTALL.md` as `doc/INSTALL.md`, the sources `package.toml` names,
which optzst keeps in `package.tar` and lays out nowhere. `tar/qemu/qemu/`
holds the installed tree, with QEMU's `COPYING` and its notice under
`share/doc/qemu/`, its licensing's sources, laid out nowhere too; with no
manual built, nothing else is under `share/doc/`.
`tar/qemu-<project>/qemu/` holds a firmware project's images and its license
text, and `tar/qemu-<dep>/qemu/` a dep's libraries and its license text, as
above. A file any tar lays
out that is named for a license, a copying, a copyright, or a notice, other
than its toml's sources, stops the build. `package/` holds `package.toml`,
each tar's toml, and `target.toml`. optzst takes files at 0755 or 0644,
directories, and links at or below their own directories, so the modes are set
and any other link refused.

QEMU's programs name no fixed path: QEMU rebases every directory it was
configured with onto its binary's own location; the firmware and vhost-user
descriptors, whose formats name absolute paths, are left out, as is the
desktop entry, which no QEMU program reads, and the two firmware license texts
QEMU's install lays in `share/qemu/`; and `patch/qemu/01-tapsets/` makes the
SystemTap tapsets name no binary and `qemu-trace-stap` give its copies bound
to its binary ahead of a system QEMU's tapsets.

## The checks

`linux check` runs in a container of the base given `check/<family>.list`,
the system's packages `INSTALL.md` names, none of QEMU's among them, on the
tree with every other tar laid over it, as install lays it: `lib/` holds QEMU's
modules and what the dep tars lay there alone; each program and module finds
every library it links; each system emulator, tool, and helper answers its
version; OpenSBI boots under TCG from the tree's own firmware; the quiet image
boots `SBI_PAYLOAD`, twelve supervisor instructions written in the script as
their stored bytes, which write `Q` through SBI's debug console and shut down
through its system reset, so the UART holds `Q` alone and QEMU exits 0, where
QEMU's own image prints its banner first; and the
user-mode emulators, static and dynamic, run the base's own `/bin/true`. QEMU
loads every module but the block modules, which only a drive's use loads:
`qemu-system-x86_64` runs its `-display`, `-audiodev`, and `-chardev help` and
every system emulator its `-device help`, a module bound to a target loading
only in that target's emulator, each under `LD_DEBUG=files`. A help exits 0
after a module fails to load, so a run fails on a non-zero exit or on QEMU's
`failed to open module`, `failed to initialize module`, or `error trying to
access`, and every such module must show as initialized, `calling init`, in
some run.
