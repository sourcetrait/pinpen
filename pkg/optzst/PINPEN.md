# Pin Pen

Third-party projects pinned to one version, each carried in a tar of its own.

## qemu

- Upstream: QEMU 11.2.0-rc4, https://www.qemu.org, built from its source at
  `v11.2.0-rc4`, commit `20c0565dea3cafee2ac9f1e9e28b4ee2b1df7746`.
- License: GPL-2.0-only, QEMU's as a whole; the firmware it installs keeps its
  own licenses, which QEMU's `pc-bios/README` names, carried as
  `qemu/share/doc/qemu/pc-bios/README` with EDK2's `edk2-licenses.txt` beside
  it.
- Libraries: every library its programs and modules link is carried in
  `qemu/lib/`, but the C library and the system's own GPU and audio-server
  libraries, which its modules load where the system has them. Each carried
  library's license texts are in `qemu/share/licenses/<package>/`, named for
  the distribution package it was taken from.
- Host requirements: a few features use the system's own programs and data,
  which the package doesn't carry: VNC's SASL authentication its Cyrus SASL
  plugins, `qemu-keymap` its XKB data, `-nic passt` the `passt` program, and
  slirp's `smb=` Samba's `smbd` at `/usr/sbin/smbd`.
- Static emulators: its user-mode emulators are also built static,
  `qemu/bin/qemu-<target>-static`, with the C library, GLib, PCRE2, and zlib
  linked in, their license texts beside the rest.
- Patches: none.
