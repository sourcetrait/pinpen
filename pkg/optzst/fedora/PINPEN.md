# Pin Pen

Third-party projects pinned to one version, each carried in a tar of its own.

## qemu

- Upstream: QEMU 11.2.0-rc4, https://www.qemu.org, built from its source at
  `v11.2.0-rc4`, commit `20c0565dea3cafee2ac9f1e9e28b4ee2b1df7746`.
- License: GPL-2.0-only, QEMU's as a whole; the firmware images it installs from
  the projects under its `roms/` keep their own licenses, each project's in a
  tar of its own, as Firmware names them.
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
- Firmware: QEMU's prebuilt images of the projects under its `roms/`, which it
  installs in `qemu/share/qemu/`, carried as its source carries them, each
  project's in a tar of its own under that project's license, built from the
  commit named:
  - EDK II, https://github.com/tianocore/edk2, `edk2-stable202608`, commit
    `2970e5699ba6267f3384ffab20f96647578aebc8`, `edk2-aarch64-vars.fd` from
    `89910a39dcfd788057caa5d88b7e76e112d187b5`, `edk2-riscv64-vars.fd` from
    `edc6681206c1a8791981a2f911d2fb8b3d2f5768`, `edk2-loongarch64-vars.fd` from
    `b158dad150bf02879668f72ce306445250838201`: `qemu-edk2.tar`,
    BSD-2-Clause-Patent.
  - Hexagon Hypervisor, https://github.com/qualcomm/hexagon-hypervisor,
    `update_20260805`, commit `23d5bde4313c1e63ba64dd5d7f542b1055188ef8`:
    `qemu-hexagon-hypervisor.tar`, BSD-3-Clause.
  - iPXE, https://github.com/ipxe/ipxe, commit
    `4bd064de239dab2426b31c9789a1f4d78087dc63`, `pxe-e1000.rom`,
    `pxe-eepro100.rom`, `pxe-ne2k_pci.rom`, `pxe-pcnet.rom`, `pxe-rtl8139.rom`,
    and `pxe-virtio.rom` from `7aee315f61aaf1be6d2fff26339f28a1137231a5`:
    `qemu-ipxe.tar`, GPL-2.0-only.
  - OpenBIOS, https://github.com/openbios/openbios, commit
    `e5ac46dd24e6216c36aa80462af25457e7029440`, `QEMU,tcx.bin` from
    `b95d5338f321498a11937ce52ecce510414d4582`, `QEMU,cgthree.bin` from
    `888126272f92294b0da45158393f1b862742cf6b`: `qemu-openbios.tar`,
    GPL-2.0-only.
  - OpenSBI, https://github.com/riscv-software-src/opensbi, `v1.8.1`, commit
    `74434f255873d74e56cc50aa762d1caf24c099f8`: `qemu-opensbi.tar`,
    BSD-2-Clause, with `opensbi-riscv64-generic-fw_dynamic-quiet.bin`, which
    Pin Pen builds from the same commit with its boot prints off.
  - QEMU PALcode, https://github.com/rth7680/qemu-palcode, commit
    `99d9b4dcf27d7fbcbadab71bdc88ef6531baf6bf`: `qemu-palcode.tar`,
    GPL-2.0-or-later.
  - qboot, https://github.com/bonzini/qboot, commit
    `8ca302e86d685fa05b16e2b208888243da319941`: `qemu-qboot.tar`, GPL-2.0-only.
  - QemuMacDrivers, https://github.com/ozbenh/QemuMacDrivers, commit
    `90c488d5f4a407342247b9ea869df1c2d9c8e266`: `qemu-qemumacdrivers.tar`,
    GPL-2.0-only.
  - SeaBIOS, https://github.com/coreboot/seabios, `rel-1.17.0`, commit
    `b52ca86e094d19b58e2304417787e96b940e39c6`: `qemu-seabios.tar`,
    LGPL-3.0-only.
  - SeaBIOS-hppa, https://github.com/hdeller/seabios-hppa, `seabios-hppa-v27`,
    commit `097a423f1b40bd4ead0d41219b59b204ebbdcb54`: `qemu-seabios-hppa.tar`,
    LGPL-3.0-only.
  - skiboot, https://github.com/open-power/skiboot, commit
    `785a5e3070a86e18521e62fe202b87209de30fa2`: `qemu-skiboot.tar`, Apache-2.0.
  - SLOF, https://gitlab.com/qemu-project/SLOF, `qemu-slof-20260627`, commit
    `47457c9078a217150aa1634f2657e6804fbde467`: `qemu-slof.tar`, BSD-3-Clause.
  - U-Boot, https://github.com/u-boot/u-boot, `v2021.07`, commit
    `840658b093976390e9537724f802281c9c8439f5`: `qemu-u-boot.tar`, GPL-2.0-only.
  - U-Boot Sam460ex, https://github.com/zbalaton/u-boot-sam460ex, commit
    `1e5f4a1607cc6713d27ffe48dd9de84e69cfc1c2`: `qemu-u-boot-sam460ex.tar`,
    GPL-2.0-only.
  - vbootrom, https://github.com/google/vbootrom, commit
    `1c8e9510b22c5b0fd7d7753f08042a4bcbd2939d`: `qemu-vbootrom.tar`, Apache-2.0.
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
