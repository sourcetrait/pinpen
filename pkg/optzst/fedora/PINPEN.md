# Pin Pen

Third-party projects pinned to one version, each carried in a tar of its own.

## qemu

- Upstream: QEMU 11.2.0-rc4, https://www.qemu.org, built from its source at
  `v11.2.0-rc4`, commit `20c0565dea3cafee2ac9f1e9e28b4ee2b1df7746`.
- License: GPL-2.0-only, QEMU's as a whole; the firmware it installs keeps its
  own licenses, which QEMU's `pc-bios/README` names.
- Libraries: its programs and modules link the system's own libraries, as a
  distribution's QEMU package does; the package's `INSTALL.md` names the
  packages holding them on each distribution it is built for.
- Host requirements: a few features use the system's own programs and data,
  which the package doesn't carry: VNC's SASL authentication its Cyrus SASL
  plugins, `qemu-keymap` its XKB data, `-nic passt` the `passt` program, and
  slirp's `smb=` Samba's `smbd` at `/usr/sbin/smbd`.
- Static emulators: its user-mode emulators are also built static,
  `qemu/bin/qemu-<target>-static`, with the C library, GLib, PCRE2, and zlib
  linked in. QEMU's
  `qemu/bin/qemu-binfmt-conf.sh` registers them given their directory,
  `--qemu-path <install>/qemu/bin --qemu-suffix -static`; without
  `--qemu-path` it names `/usr/local/bin`.
- Install path: QEMU's programs run from wherever the install is, finding
  their data, firmware, modules, and helpers relative to their own binary. So
  it ships no firmware or vhost-user descriptors, whose formats name absolute
  paths: management tools such as libvirt find their firmware in the
  system's own firmware directories, and QEMU run directly takes firmware and
  `vhost-user-gpu` by path. Nor does it ship QEMU's desktop entry, which no
  QEMU program reads.
- Tracing: the SystemTap tapsets in `qemu/share/systemtap/tapset/` name no
  binary, so they bind to the process `stap` targets with `-x <pid>` or
  `-c <command>`. SystemTap prefers the tapsets in its own directory to any of
  the same name given by `-I`, a system QEMU's among them, so they are given
  as its own directory and the system's after them:
  `SYSTEMTAP_TAPSET=<install>/qemu/share/systemtap/tapset stap -I
  /usr/share/systemtap/tapset -x <pid> ...`, neither directory written with a
  trailing `/`, which keeps SystemTap from matching their names.
  `qemu/bin/qemu-trace-stap` does so itself, tracing a binary system-wide or
  by `--pid`, as QEMU's own does.
  A system-wide trace by `stap` alone, with no `-x` or `-c`, names the
  binary's path in its probes,
  `process("<install>/qemu/bin/qemu-system-x86_64").mark("<event>")`.
  SystemTap reads `*`, `?`, and `[` in a binary's path as a glob and takes no
  `"` or `\` in one, so it can't trace a binary under such a path by its path
  or by `-c`, and `qemu-trace-stap` refuses one.
- RISC-V virt: under KVM's in-kernel AIA, `-machine virt,aia=aplic-imsic`
  takes the interrupt identities the host allows a guest, 63 on a SpacemiT
  K3, where QEMU 11.2.0-rc4 fails to start on such a host, and as many
  irqchip sources, at most 96. The machine properties `aia-ids` and
  `irqchip-sources` set them: `aia-ids` is 63 to 2047, one less than a
  multiple of 64, with `aia=aplic-imsic` alone; `irqchip-sources` is 1 to
  1023. Under TCG they default to 255 and 96.
- Patches: `patch/qemu/01-tapsets/0001-tapsets-name-no-install-path.patch`,
  the tapsets naming no install path and `qemu-trace-stap` binding them to its
  binary's real path ahead of the system's, GPL-2.0-or-later; and the four
  patches of `patch/qemu/02-virt-aia-size/`, virt's AIA sized by `aia-ids` and
  `irqchip-sources`, KVM's own count their default, and the platform bus's
  lines placed below the sources, GPL-2.0-or-later, with
  `0002-hw-core-platform-bus-no-lines.patch` LGPL-2.1-or-later.
- Deps: vdeplug4's `libvdeplug`, for `-netdev vde`, with its plugins, and
  s2argv-execs' `libexecs`, which its `cmd` plugin links, Fedora packaging
  neither: built from source, vdeplug4 at https://github.com/rd235/vdeplug4
  `v4.0.1`, commit `d482de1719ba198d020e756a9c81fb436f601267`, and
  s2argv-execs at https://github.com/virtualsquare/s2argv-execs `1.4`, commit
  `d357705f8678f5299d90fc33245b8783cfd0d29c`, each in a tar of its own laid
  over `qemu/lib/`: `qemu-vdeplug4.tar` under GPL-2.0-or-later, its library
  and plugins LGPL-2.1-or-later but `libvdeplug_mod`, which every plugin
  links, GPL-2.0-or-later, and `qemu-s2argv-execs.tar` under
  LGPL-2.1-or-later.
