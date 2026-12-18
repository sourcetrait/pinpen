#!/usr/bin/env nu
# Pin Pen's build: each pin built from its source on the machine a target is
# for, and the pinpen package's input laid out as optzst's create reads it.
#
# Usage, on the machine a Linux target is for:
#
#     nu build.nu linux --sources <dir> --out <dir> --base <image> [--jobs <n>] [--links <n>]
#
# leaves pinpen.tar, the input and its build.nuon, in --out, its path the last
# line. `nu build.nu clean <out>` removes what a killed run left. `linux
# setup`, `linux build`, and `linux check` run inside the build's containers.

# Pin Pen's build/, where this script sits.
const HERE: directory = path self .

# The one-time images' repository and the work directories' prefix.
const IMAGE: string = 'localhost/pinpen-build'
const WORK_PREFIX: string = '.pinpen-build-'

# Where a container takes Pin Pen, the build's work, its output, and nu.
const SRC: path = '/src'
const WORK: path = '/work'
const OUT: path = '/out'
const NU: path = '/usr/local/bin/nu'

# Where QEMU installs, relocatable, and where a check mounts the tree.
const PREFIX: path = '/opt/pinpen/qemu'

# The files a build needs in Pin Pen.
const NEEDED: list<string> = [
    'VERSION' 'LICENSE-AGPL-3.txt' 'DEED-AGPL-3.txt' 'COPYRIGHT.txt'
    'pin/qemu.ver' 'pin/qemu/configure' 'pin/opensbi.ver' 'pin/opensbi/Makefile'
    'build/build.nu' 'build/linux/Containerfile' 'build/linux/configure/common.list'
    'build/linux/firmware/qemu.list'
    'pkg/optzst/linux/PINPEN.md' 'pkg/optzst/linux/package.toml'
    'pkg/optzst/linux/qemu.package.toml' 'pkg/optzst/linux/qemu/COPYRIGHT.txt'
]

# The tars the build lays out, which package.toml must declare, no more.
const TARS: list<string> = ['pinpen.tar' 'qemu.tar']

# OpenSBI's quiet image, built from pin/opensbi with its boot prints off,
# beside QEMU's own images under share/qemu/.
const QUIET_OPENSBI: string = 'opensbi-riscv64-generic-fw_dynamic-quiet.bin'

# The quiet image's check payload, a supervisor program of twelve
# instructions, each its four bytes as stored, little-endian: the debug
# console's write of one byte, Q, then the system reset's shutdown.
const SBI_PAYLOAD: list<string> = [
    'B7484244' # lui a7, 0x44424: DBCN, 0x4442434e
    '9388E834' # addi a7, a7, 0x34e
    '13082000' # addi a6, zero, 2: sbi_debug_console_write_byte
    '13051005' # addi a0, zero, 0x51: Q
    '73000000' # ecall
    'B7585253' # lui a7, 0x53525: SRST, 0x53525354
    '93884835' # addi a7, a7, 0x354
    '13080000' # addi a6, zero, 0: sbi_system_reset
    '13050000' # addi a0, zero, 0: shutdown
    '93050000' # addi a1, zero, 0: no reason
    '73000000' # ecall
    '6F000000' # jal zero, 0: held should the reset return
]

# The package's arch for each machine's.
const ARCHES: record<x86_64: string, aarch64: string, riscv64: string> = {
    x86_64: 'x86-64'
    aarch64: 'aarch64'
    riscv64: 'riscv64'
}

# A Linux target's package input, built on this machine in a one-time podman
# container on the target's distribution, checked, and left in --out as
# pinpen.tar; its path is the last line.
export def "main linux" [
    --sources: path  # Pin Pen, whose root is its project
    --out: path      # where pinpen.tar lands
    --base: string   # the target's distribution, the image the build runs on
    --jobs: int = 4  # make's jobs
    --links: int = 2 # the links meson runs at once, each taking memory
]: nothing -> nothing {
    if $sources == null or $out == null or $base == null {
        error make {msg: 'linux needs --sources, --out, and --base'}
    }
    if $jobs < 1 or $links < 1 {
        error make {msg: $'--jobs and --links take a count: ($jobs), ($links)'}
    }
    let sources: path = ($sources | path expand --strict)
    for file in $NEEDED {
        if not ($sources | path join $file | path exists) {
            error make {msg: $'no ($file) in ($sources)'}
        }
    }
    mkdir $out
    let out: path = ($out | path expand --strict)
    let stamp: string = (date now | date to-timezone UTC | format date '%Y%m%d%H%M%S')
    let run: record<image: string, work: path, base: string, pulled: bool, earlier: string> = {
        image: $'($IMAGE):($stamp)'
        work: ($out | path dirname | path join $'($WORK_PREFIX)($stamp)')
        base: $base
        pulled: (not (image-exists $base))
        earlier: (image-id $base)
    }
    mkdir $run.work
    let failure = try { linux-run $run $sources $out $jobs $links; null } catch {|caught| $caught }
    clean-run $run
    if $failure != null {
        print --stderr $failure.rendered
        exit 1
    }
    let tar: path = ($out | path join 'pinpen.tar')
    ^tar -C $out -cf $tar input build.nuon
    print $tar
}

# What a killed linux run left: the one-time images, and the work directories
# beside the out it was given.
export def "main clean" [
    out: path # the out the killed run was given
]: nothing -> nothing {
    let images: list<string> = (
        ^podman images --format '{{.Repository}}:{{.Tag}}'
        | lines
        | where {|image| $image starts-with $'($IMAGE):' }
    )
    for image in $images {
        ^podman rmi --force $image | complete | ignore
    }
    let beside: path = ($out | path expand | path dirname)
    let works: list<path> = (
        ls --all $beside
        | where type == dir
        | each {|entry| $entry.name }
        | where {|dir| ($dir | path basename) =~ ('^\.pinpen-build-[0-9]{14}$') }
    )
    for work in $works {
        remove-work $work
    }
    print $'removed ($images | length) images and ($works | length) work directories'
}

# A family's package list installed in a container of Pin Pen's: the base's
# package manager picks the family, and <family>.list from the directory given
# is installed whole.
export def "main linux setup" [
    lists: path # packages/ for the build's image, check/ for a check
]: nothing -> nothing {
    let lists: path = ($lists | path expand --strict)
    let family: string = (family)
    let packages: list<string> = (listed ($lists | path join $'($family).list'))
    match $family {
        'fedora' => {
            ^dnf install -y ...$packages
            ^dnf clean all
        }
        'ubuntu' => {
            with-env {DEBIAN_FRONTEND: 'noninteractive'} {
                ^apt-get update
                ^apt-get install -y ...$packages
            }
            remove-all (glob '/var/lib/apt/lists/*')
        }
        _ => {
            arch-setup $packages
        }
    }
}

# Pin Pen's pins built in its one-time container for the container's own
# architecture, and the package's input laid out in the out.
export def "main linux build" [
    --jobs: int = 4  # make's jobs
    --links: int = 2 # the links meson runs at once
]: nothing -> nothing {
    $env.LC_COLLATE = 'C'
    let semver: string = (one-word ($SRC | path join 'VERSION'))
    if not ($semver =~ '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$') {
        error make {msg: $"VERSION holds no version: '($semver)'"}
    }
    let version: string = (one-word ($SRC | path join 'pin' 'qemu.ver'))
    if not ($version =~ '^[0-9]+\.[0-9]+\.[0-9]+(-rc[0-9]+)?$') {
        error make {msg: $"pin/qemu.ver holds no QEMU version: '($version)'"}
    }
    let machine: string = (^uname -m | str trim)
    let arch: string = ($ARCHES | get -o $machine | default '')
    if $arch == '' {
        error make {msg: $'no package for ($machine)'}
    }
    let family: string = (family)
    # The variant's package files, pkg/optzst/<family>/, each its own or a link
    # back to pkg/optzst/linux/'s where verbatim.
    let optzst: path = ($SRC | path join 'pkg' 'optzst' $family)
    for file in ['package.toml' 'qemu.package.toml' 'qemu/COPYRIGHT.txt' 'PINPEN.md' 'INSTALL.md'] {
        if not ($optzst | path join $file | path exists) {
            error make {msg: $'pkg/optzst/($family)/ holds no ($file), which the ($family) variant packages'}
        }
    }
    let pinpen_md: string = (open --raw ($optzst | path join 'PINPEN.md'))
    if not ($pinpen_md | str contains $'QEMU ($version),') {
        error make {msg: $"pkg/optzst/($family)/PINPEN.md names no QEMU ($version), pin/qemu.ver's"}
    }
    let lists: path = ($SRC | path join 'build' 'linux' 'configure')
    let args: list<string> = (
        (listed ($lists | path join 'common.list'))
        ++ (listed ($lists | path join $'($family)-($machine).list'))
    )
    let static: list<string> = (listed ($lists | path join 'static.list'))
    let qemu: path = (copy-qemu)
    let staged: string = (one-word ($qemu | path join 'VERSION'))
    let pinned: string = (qemu-version $version)
    if $staged != $pinned {
        error make {msg: $"pin/qemu holds QEMU ($staged), where pin/qemu.ver's ($version) is ($pinned): the submodule is not at its gitlink"}
    }
    apply-patches $qemu
    let deps_list: path = ($SRC | path join 'build' 'linux' 'deps' $'($family)-($machine).list')
    let deps: list<string> = (if ($deps_list | path exists) { listed $deps_list } else { [] })
    let built: record<prefix: path, files: table<dep: string, files: list<string>>> = (build-deps $deps $jobs)
    let installed: path = (if ($deps | is-empty) {
        build-qemu $qemu $args $static $jobs $links
    } else {
        with-env {PKG_CONFIG_PATH: (dep-pkg-config $built.prefix)} {
            build-qemu $qemu ($args ++ (dep-flags $built.prefix)) $static $jobs $links
        }
    })
    # The install runs before any dep tar is laid out, its deps' libraries
    # still in the prefix.
    let notice: record<line: string, year: string, owner: string> = (
        with-env {LD_LIBRARY_PATH: (dep-library-path $built.prefix)} {
            held-version $qemu $installed $version
        }
    )
    held-tracing $installed
    build-opensbi $installed $machine $jobs
    lay-input $qemu $installed $optzst $built $semver $arch $notice
    print $"build: pinpen ($semver)'s input laid out for linux ($arch), QEMU ($version) in it"
}

# A built QEMU tree held to running in a container of its base given
# check/<family>.list, the system's packages holding the libraries QEMU links
# as INSTALL.md names them, none of QEMU's packages among them: its lib/
# holding QEMU's modules and what the dep tars lay there alone, every
# program's and module's libraries found, and the tree run.
export def "main linux check" [
    tree: path       # QEMU's installed ./qemu/, the dep tars laid over it, read-only
    ...deps: string  # what the dep tars lay in lib/ beside QEMU's modules
]: nothing -> nothing {
    let tree: path = ($tree | path expand --strict)
    main linux setup ($HERE | path join 'linux' 'check')
    mut failed: list<string> = []
    let libs: list<string> = (ls ($tree | path join 'lib') | get name | each {|name| $name | path basename } | sort)
    let expected: list<string> = (['qemu'] ++ $deps | uniq | sort)
    if $libs != $expected {
        $failed = ($failed | append $"lib/ holds ($libs | str join ', '), where it takes ($expected | str join ', ')")
    }
    let modules: list<path> = (glob ($tree | path join 'lib' 'qemu' '*.so') | sort)
    if ($modules | is-empty) {
        $failed = ($failed | append 'the tree holds no module')
    }
    let files: list<path> = (
        (glob ($tree | path join 'bin' '*') | sort)
        ++ (glob ($tree | path join 'libexec' '*') | sort)
        ++ $modules
    )
    for file in $files {
        if not (is-elf $file) { continue }
        for name in (missing $file) {
            $failed = ($failed | append $'(relative $file $tree) lacks ($name)')
        }
    }
    refuse $failed
    print 'check: every library found on the system'
    refuse ((runs-programs $tree) ++ (runs-modules $tree))
    print 'check: the tree runs on its system'
}

# The image built on the base, the pins built in it, and the tree checked in
# a container of the base given the system's packages INSTALL.md names.
def linux-run [
    run: record<image: string, work: path, base: string, pulled: bool, earlier: string>
    sources: path
    out: path
    jobs: int
    links: int
]: nothing -> nothing {
    let nu_copy: path = ($run.work | path join 'nu')
    ^install -m 0755 $nu.current-exe $nu_copy
    let script: path = ($SRC | path join 'build' 'build.nu')
    let mounts: list<string> = [
        '--volume' $'($sources):($SRC):ro,Z'
        '--volume' $'($nu_copy):($NU):ro,Z'
    ]
    let linux: path = ($sources | path join 'build' 'linux')
    (
        ^podman build '--pull=newer' '--layers=false' '--force-rm'
            '--tag' $run.image
            '--file' ($linux | path join 'Containerfile')
            '--build-arg' $'BASE=($run.base)'
            ...$mounts
            $linux
    )
    (
        ^podman run '--rm' '--init' ...$mounts
            '--volume' $'($run.work):($WORK):Z'
            '--volume' $'($out):($OUT):Z'
            $run.image $NU $script 'linux' 'build' '--jobs' $jobs '--links' $links
    )
    let laid: bool = (
        ($out | path join 'input' | path exists)
        and ($out | path join 'build.nuon' | path exists)
    )
    if not $laid {
        error make {msg: $'the build left no input or no build.nuon in ($out)'}
    }
    # The tree checked as install lays it, every other tar over qemu.tar's.
    let tars: path = ($out | path join 'input' 'tar')
    let roots: list<path> = (glob ($tars | path join 'qemu-*' 'qemu') | sort)
    let tree: path = (if ($roots | is-empty) {
        $tars | path join 'qemu' 'qemu'
    } else {
        let merged: path = ($run.work | path join 'check-tree')
        mkdir $merged
        ^cp -a $'($tars)/qemu/qemu/.' $'($merged)/'
        for root in $roots {
            ^cp -a $'($root)/.' $'($merged)/'
        }
        $merged
    })
    # What the dep tars lay in lib/, the firmware tars laying none.
    let deps: list<string> = (
        $roots
        | where {|root| ($root | path join 'lib' | path exists) }
        | each {|root| ls ($root | path join 'lib') | get name | each {|name| $name | path basename } }
        | flatten
        | uniq
    )
    let checks: list<string> = ($mounts ++ ['--volume' $'($tree):($PREFIX):ro,Z'])
    ^podman run '--rm' '--init' ...$checks $run.base $NU $script 'linux' 'check' $PREFIX ...$deps
}

# What a run made removed: its image, the base where it pulled it or the one a
# newer pull left untagged, and its work directory.
def clean-run [
    run: record<image: string, work: path, base: string, pulled: bool, earlier: string>
]: nothing -> nothing {
    ^podman rmi --force $run.image | complete | ignore
    if $run.pulled {
        ^podman rmi $run.base | complete | ignore
    } else if ($run.earlier != '') and ((image-id $run.base) != $run.earlier) {
        # Only an image no tag names any more goes, so one a user tagged stays.
        let tags = (^podman image inspect --format '{{len .RepoTags}}' $run.earlier | complete)
        if ($tags.exit_code == 0) and (($tags.stdout | str trim) == '0') {
            ^podman rmi $run.earlier | complete | ignore
        }
    }
    remove-work $run.work
}

# A work directory removed; a file a container made under an ID of its own
# goes from inside the user namespace.
def remove-work [work: path]: nothing -> nothing {
    if ($work | path exists) {
        try { rm --recursive --force $work } catch { ^podman unshare rm -rf $work }
    }
}

# Paths removed, where there are any.
def remove-all [paths: list<path>]: nothing -> nothing {
    if ($paths | is-not-empty) {
        rm --recursive --force ...$paths
    }
}

# Whether podman holds an image.
def image-exists [image: string]: nothing -> bool {
    (^podman image exists $image | complete).exit_code == 0
}

# An image's ID, empty where podman holds none.
def image-id [image: string]: nothing -> string {
    let found = (^podman image inspect --format '{{.Id}}' $image | complete)
    if $found.exit_code == 0 { $found.stdout | str trim } else { '' }
}

# The base's family by its package manager: dnf Fedora's, apt-get Debian's,
# and pacman Arch's.
def family []: nothing -> string {
    let managers: list<record<manager: string, family: string>> = [
        {manager: 'dnf', family: 'fedora'}
        {manager: 'apt-get', family: 'ubuntu'}
        {manager: 'pacman', family: 'arch'}
    ]
    let found = ($managers | where {|row| which $row.manager | is-not-empty })
    if ($found | is-empty) {
        error make {msg: 'the base has neither dnf, apt-get, nor pacman'}
    }
    $found.0.family
}

# Arch's pacman made ready and the list installed: the base ships no keyring,
# so the container makes its own, the keyring's package first where the
# mirror's is newer, then the whole system upgraded as the list installs, with
# no download sandbox, which rootless podman refuses.
def arch-setup [packages: list<string>]: nothing -> nothing {
    ^pacman-key --init
    ^pacman-key --populate
    ^pacman -Sy --noconfirm --disable-sandbox
    let mirror: string = (
        ^pacman -Si core/archlinux-keyring
        | lines
        | parse --regex '^Version\s*:\s*(?<version>\S+)'
        | get -o 0.version
        | default ''
    )
    let installed: string = (
        ^pacman -Q archlinux-keyring | str trim | split row ' ' | get -o 1 | default ''
    )
    if ($mirror == '') or ($installed == '') {
        error make {msg: $"archlinux-keyring's versions unread: mirror '($mirror)', installed '($installed)'"}
    }
    if (^vercmp $mirror $installed | str trim | into int) > 0 {
        ^pacman -S --noconfirm --disable-sandbox archlinux-keyring
    }
    ^pacman -Su --noconfirm --needed --disable-sandbox ...$packages
    remove-all (glob '/var/cache/pacman/pkg/*')
}

# A list file's lines, blank ones dropped, refused missing or empty.
def listed [list: path]: nothing -> list<string> {
    if not ($list | path exists) {
        error make {msg: $'no list ($list)'}
    }
    let items: list<string> = (open --raw $list | lines | where {|line| ($line | str trim) != '' })
    if ($items | is-empty) {
        error make {msg: $'($list) lists nothing'}
    }
    $items
}

# A file's text with every space removed.
def one-word [file: path]: nothing -> string {
    open --raw $file | str replace --all --regex '\s' ''
}

# The VERSION QEMU's source holds for a release or a release candidate: x.y.z
# as it is, and candidate N of x.y.0 as x.(y-1).(90+N), of x.0.0 as
# (x-1).2.(90+N), QEMU making three releases a year.
def qemu-version [version: string]: nothing -> string {
    let parts = ($version | parse --regex '^(?<major>[0-9]+)\.(?<minor>[0-9]+)\.(?<micro>[0-9]+)(?:-rc(?<rc>[0-9]+))?$')
    if ($parts | is-empty) {
        error make {msg: $"no QEMU version in '($version)'"}
    }
    let found = ($parts | first)
    if ($found.rc | is-empty) {
        return $'($found.major).($found.minor).($found.micro)'
    }
    let major: int = ($found.major | into int)
    let minor: int = ($found.minor | into int)
    let micro: int = (90 + ($found.rc | into int))
    if $minor > 0 { $'($major).($minor - 1).($micro)' } else { $'($major - 1).2.($micro)' }
}

# A path relative to a root, or as given outside it.
def relative [file: path, root: path]: nothing -> string {
    let prefix: string = $'($root)/'
    if ($file | str starts-with $prefix) {
        $file | str substring ($prefix | str length)..
    } else {
        $file
    }
}

# Whether a file, its link followed, is an ELF.
def is-elf [file: path]: nothing -> bool {
    if not ($file | path exists) { return false }
    if ($file | path expand | path type) != 'file' { return false }
    (^head -c 4 $file | into binary) == 0x[7f 45 4c 46]
}

# Whether a file may be run.
def is-executable [file: path]: nothing -> bool {
    (^test -x $file | complete).exit_code == 0
}

# QEMU's source copied from pin/qemu into the work, the stage being read-only.
def copy-qemu []: nothing -> path {
    let source: path = ($SRC | path join 'pin' 'qemu')
    if not (is-executable ($source | path join 'configure')) {
        error make {msg: 'pin/qemu holds no QEMU source'}
    }
    let qemu: path = ($WORK | path join 'qemu')
    ^cp -a $source $qemu
    print "build: QEMU's source copied from pin/qemu"
    $qemu
}

# Each dep its target's deps/ list names copied from its submodule into the
# work, the stage being read-only, and built into one staging prefix there by
# its own build, in the list's order: CMake's, meson's, or igvm's Makefile, as
# its tree holds one. The prefix is the answer, with what each dep's install
# added to it.
def build-deps [
    deps: list<string>
    jobs: int
]: nothing -> record<prefix: path, files: table<dep: string, files: list<string>>> {
    let prefix: path = ($WORK | path join 'dep')
    mkdir $prefix
    mut added: list<record<dep: string, files: list<string>>> = []
    for name in $deps {
        let before: list<string> = (glob ($prefix | path join '**' '*') --no-dir)
        let source: path = ($SRC | path join 'dep' $name)
        if not ($source | path exists) or (ls $source | is-empty) {
            error make {msg: $'dep/($name) holds no source: its submodule is not staged at its gitlink'}
        }
        let tree: path = ($WORK | path join 'deps' $name)
        mkdir ($tree | path dirname)
        ^cp -a $source $tree
        # A Rust dep whose tag holds no Cargo.lock takes Pin Pen's, its crates
        # pinned as the pins are.
        let lock: path = ($SRC | path join 'dep' $'($name).Cargo.lock')
        if ($lock | path exists) {
            ^install -m 0644 $lock ($tree | path join 'Cargo.lock')
        }
        if ($tree | path join 'CMakeLists.txt' | path exists) {
            build-cmake $tree $prefix $jobs
        } else if ($tree | path join 'meson.build' | path exists) {
            build-meson $tree $prefix $jobs
        } else if ($tree | path join 'igvm_c' 'Makefile' | path exists) {
            build-igvm $tree $prefix $jobs
        } else {
            error make {msg: $'dep/($name) holds no CMakeLists.txt, meson.build, or igvm_c/Makefile'}
        }
        let files: list<string> = (glob ($prefix | path join '**' '*') --no-dir | where {|file| $file not-in $before })
        $added = ($added | append {dep: $name, files: $files})
        print $'build: dep/($name) built into the staging prefix, ($files | length) files'
    }
    {prefix: $prefix, files: $added}
}

# A CMake dep, s2argv-execs and vdeplug4, installed to the prefix with the
# prefix as its prefix path: vdeplug4 checks that libexecs exists, then
# includes execs.h and links -lexecs by the toolchain's own search paths, so
# its compiler and linker are given the prefix's include and libraries.
def build-cmake [tree: path, prefix: path, jobs: int]: nothing -> nothing {
    let build: path = ($tree | path join 'build')
    # A plugin in lib/vdeplug/ finds libvdeplug_mod and libexecs in lib/.
    let rpath: string = '-DCMAKE_INSTALL_RPATH=$ORIGIN:$ORIGIN/..'
    with-env {CFLAGS: $'-I($prefix)/include', LDFLAGS: $'-L($prefix)/lib64 -L($prefix)/lib'} {
        ^cmake -S $tree -B $build $'-DCMAKE_INSTALL_PREFIX=($prefix)' $'-DCMAKE_PREFIX_PATH=($prefix)' $rpath
        ^cmake --build $build --parallel $jobs
        ^cmake --install $build
    }
}

# A meson dep, rutabaga_gfx, with its C FFI, its libraries in the prefix's lib.
def build-meson [tree: path, prefix: path, jobs: int]: nothing -> nothing {
    let build: path = ($tree | path join 'build')
    ^meson setup $build $tree $'--prefix=($prefix)' '--libdir=lib' '-Dffi=true'
    ^meson compile -C $build -j $jobs
    ^meson install -C $build
}

# igvm, built and installed by its C binding's Makefile under the prefix, cargo
# held to the workspace's Cargo.lock, dep/igvm.Cargo.lock, or stopping.
def build-igvm [tree: path, prefix: path, jobs: int]: nothing -> nothing {
    let binding: path = ($tree | path join 'igvm_c')
    with-env {CARGO_BUILD_JOBS: ($jobs | into string)} {
        ^make -C $binding build $'PREFIX=($prefix)' 'EXTRA_PARAMS=--locked'
        ^make -C $binding install $'PREFIX=($prefix)' 'EXTRA_PARAMS=--locked'
    }
}

# The prefix's library directories, where a dep's libraries sit until its tar
# is laid out.
def dep-library-path [prefix: path]: nothing -> string {
    ['lib64' 'lib' 'lib/x86_64-linux-gnu']
    | each {|dir| $prefix | path join $dir }
    | where {|dir| ($dir | path type) == 'dir' }
    | str join ':'
}

# The prefix's pkg-config directories, where QEMU's configure finds
# rutabaga_gfx and igvm.
def dep-pkg-config [prefix: path]: nothing -> string {
    glob ($prefix | path join '**' 'pkgconfig') | where {|dir| ($dir | path type) == 'dir' } | sort | str join ':'
}

# The prefix's include and libraries given QEMU's configure, for vdeplug4,
# which ships no pkg-config file.
def dep-flags [prefix: path]: nothing -> list<string> {
    [$'--extra-cflags=-I($prefix)/include' $'--extra-ldflags=-L($prefix)/lib64 -L($prefix)/lib']
}

# Each series of patch/qemu/, a directory of patches, applied over the source
# in its name's order, its patches in theirs.
def apply-patches [qemu: path]: nothing -> nothing {
    let root: path = ($SRC | path join 'patch' 'qemu')
    if not ($root | path exists) { return }
    for series in (ls $root | where type == dir | each {|entry| $entry.name } | sort) {
        let patches: list<path> = (glob ($series | path join '*.patch') | sort)
        if ($patches | is-empty) {
            error make {msg: $'($series) holds no patch'}
        }
        for patch in $patches {
            print $'build: applying ($series | path basename)/($patch | path basename)'
            open --raw $patch | ^patch $'--directory=($qemu)' '--strip=1' '--forward' '--batch'
        }
    }
}

# QEMU configured under the prefix, built, and installed into the work, then
# its user-mode emulators built again static, each installed as
# bin/qemu-<target>-static beside QEMU's qemu-binfmt-conf.sh; the install's
# root is the answer.
def build-qemu [
    qemu: path
    args: list<string>
    static: list<string>
    jobs: int
    links: int
]: nothing -> path {
    let configure: path = ($qemu | path join 'configure')
    let build: path = ($WORK | path join 'build')
    mkdir $build
    cd $build
    ^$configure $'--prefix=($PREFIX)' ...$args $'-Dbackend_max_links=($links)'
    ^make $'-j($jobs)'
    ^make install $'DESTDIR=($WORK)/install'
    let installed: path = $'($WORK)/install($PREFIX)'
    let static_build: path = ($WORK | path join 'build-static')
    mkdir $static_build
    cd $static_build
    ^$configure $'--prefix=($PREFIX)' ...$static $'-Dbackend_max_links=($links)'
    ^make $'-j($jobs)'
    mut emulators: int = 0
    for file in (glob ($static_build | path join 'qemu-*') | sort) {
        if not (is-elf $file) or not (is-executable $file) { continue }
        if (^readelf -l $file | str contains 'INTERP') {
            error make {msg: $"the static build's ($file | path basename) is not static"}
        }
        ^install -m 0755 $file ($installed | path join 'bin' $'($file | path basename)-static')
        $emulators += 1
    }
    if $emulators == 0 {
        error make {msg: 'the static build made no user-mode emulator'}
    }
    let binfmt: path = ($qemu | path join 'scripts' 'qemu-binfmt-conf.sh')
    ^install -m 0755 $binfmt ($installed | path join 'bin' 'qemu-binfmt-conf.sh')
    print $'build: ($emulators) static user-mode emulators'
    $installed
}

# QEMU's install held to answering its VERSION, and its copyright notice read
# from what --version prints.
def held-version [
    qemu: path
    installed: path
    version: string
]: nothing -> record<line: string, year: string, owner: string> {
    let expected: string = (one-word ($qemu | path join 'VERSION'))
    let said: list<string> = (^($installed | path join 'bin' 'qemu-system-riscv64') --version | lines)
    let first: string = ($said | get -o 0 | default '')
    if $first != $'QEMU emulator version ($expected)' {
        error make {msg: $"qemu-system-riscv64 --version answered '($first)', not 'QEMU emulator version ($expected)'"}
    }
    let line: string = ($said | get -o 1 | default '')
    let notice = ($line | parse --regex '^Copyright \(c\) [0-9]{4}-(?<year>[0-9]{4}) (?<owner>[^"\\]+)$')
    if ($notice | is-empty) {
        error make {msg: $"qemu-system-riscv64 --version gave no copyright notice: '($line)'"}
    }
    if (^($installed | path join 'bin' 'qemu-img') --version | complete).exit_code != 0 {
        error make {msg: 'qemu-img answers no version'}
    }
    print $'build: QEMU ($expected), pinned as ($version), answers its version'
    {line: $line, year: $notice.0.year, owner: $notice.0.owner}
}

# QEMU's install held to its SystemTap tracing, which QEMU's build leaves out
# where it finds no stap: qemu-trace-stap, and each system emulator's three
# tapsets.
def held-tracing [installed: path]: nothing -> nothing {
    if not (is-executable ($installed | path join 'bin' 'qemu-trace-stap')) {
        error make {msg: 'the install holds no bin/qemu-trace-stap: the build found no stap'}
    }
    let tapsets: path = ($installed | path join 'share' 'systemtap' 'tapset')
    let missing: list<string> = (
        glob ($installed | path join 'bin' 'qemu-system-*')
        | each {|file| $file | path basename }
        | each {|name| ['.stp' '-log.stp' '-simpletrace.stp'] | each {|suffix| $'($name)($suffix)' } }
        | flatten
        | where {|file| not ($tapsets | path join $file | path exists) }
    )
    if not ($missing | is-empty) {
        error make {msg: $"the install lacks tapsets: ($missing | str join ', ')"}
    }
    print 'build: SystemTap tracing installed for every system emulator'
}

# OpenSBI from pin/opensbi, its version held to pin/opensbi.ver's, built for
# QEMU's virt as the generic platform's fw_dynamic with its boot prints off,
# FW_OPTIONS=0x1 setting them off whatever QEMU's fw_dynamic record passes,
# and installed beside QEMU's own images as share/qemu/<QUIET_OPENSBI>:
# compiled natively on riscv64 and by riscv64-linux-gnu- on every other
# machine.
def build-opensbi [installed: path, machine: string, jobs: int]: nothing -> nothing {
    let source: path = ($SRC | path join 'pin' 'opensbi')
    let version: string = (one-word ($SRC | path join 'pin' 'opensbi.ver'))
    let pinned: table<major: string, minor: string> = (
        $version | parse --regex '^(?<major>[0-9]+)\.(?<minor>[0-9]+)\.[0-9]+$'
    )
    if ($pinned | is-empty) {
        error make {msg: $"pin/opensbi.ver holds no OpenSBI version: '($version)'"}
    }
    let header: string = (open --raw ($source | path join 'include' 'sbi' 'sbi_version.h'))
    let major: string = ($header | parse --regex '#define OPENSBI_VERSION_MAJOR (?<v>[0-9]+)' | get -o 0.v | default '')
    let minor: string = ($header | parse --regex '#define OPENSBI_VERSION_MINOR (?<v>[0-9]+)' | get -o 0.v | default '')
    if $major != $pinned.0.major or $minor != $pinned.0.minor {
        error make {msg: $"pin/opensbi holds OpenSBI ($major).($minor), where pin/opensbi.ver holds ($version): the submodule is not at its gitlink"}
    }
    let tree: path = ($WORK | path join 'opensbi')
    ^cp -a $source $tree
    # A fresh output directory, O=, outside the copy: a build/ a checkout's
    # earlier make left in the submodule, ignored by git, holds objects make
    # keeps whatever FW_OPTIONS says, since it tracks files and not flags.
    let out: path = ($WORK | path join 'opensbi-build')
    let cross: list<string> = (if $machine == 'riscv64' { [] } else { ['CROSS_COMPILE=riscv64-linux-gnu-'] })
    ^make '-C' $tree $'O=($out)' $'-j($jobs)' 'PLATFORM=generic' 'FW_OPTIONS=0x1' ...$cross
    let image: path = ($out | path join 'platform' 'generic' 'firmware' 'fw_dynamic.bin')
    ^install -m 0644 $image ($installed | path join 'share' 'qemu' $QUIET_OPENSBI)
    print $'build: OpenSBI ($version) built quiet as share/qemu/($QUIET_OPENSBI)'
}

# The libraries a file links that the loader finds nowhere.
def missing [file: path]: nothing -> list<string> {
    mut lost: list<string> = []
    for line in (^ldd $file | complete | get stdout | lines) {
        let words: list<string> = ($line | str trim | split row --regex '\s+')
        if (($words | get -o 1) == '=>') and (($words | get -o 2) == 'not') {
            $lost = ($lost | append $words.0)
        }
    }
    $lost
}

# The package's input laid out in the out as optzst's create reads it, from
# the variant's files Pin Pen checks in, pkg/optzst/<family>/, each copied as
# written: the tars package.toml declares, pinpen's with PINPEN.md and, as the
# sources package.toml names, Pin Pen's licensing and INSTALL.md, qemu's with
# QEMU's installed tree and its licensing's sources, each firmware project's
# with its images, and each dep's; package/'s tomls; and build.nuon beside it.
def lay-input [
    qemu: path
    installed: path
    optzst: path # the variant's pkg/optzst/<family>/
    built: record<prefix: path, files: table<dep: string, files: list<string>>> # the deps' prefix
    semver: string
    arch: string
    notice: record<line: string, year: string, owner: string>
]: nothing -> nothing {
    let variant: string = $'pkg/optzst/($optzst | path basename)'
    let firmware: list<string> = (firmware-tars)
    let dep_tars: list<string> = ($built.files | each {|dep| dep-tar-name $dep.dep })
    let tars: list<string> = ($TARS ++ ($firmware ++ $dep_tars | each {|tar| $'($tar).tar' }))
    let package: record = (open --raw ($optzst | path join 'package.toml') | from toml)
    let name: string = ($package.name? | default '')
    if $name != 'pinpen' {
        error make {msg: $"($variant)/package.toml names '($name)', not pinpen"}
    }
    let version: string = ($package.version? | default '')
    if $version != $semver {
        error make {msg: $"($variant)/package.toml holds version '($version)', where VERSION holds ($semver)"}
    }
    let declared: list<string> = ($package.tar? | default [] | each {|tar| $tar.filename })
    if $declared != $tars {
        let named: string = ($declared | str join ', ')
        error make {msg: $"($variant)/package.toml declares ($named), where the build lays out ($tars | str join ', ')"}
    }
    let copyright: path = ($optzst | path join 'qemu' 'COPYRIGHT.txt')
    let held: string = (open --raw $copyright | lines | get -o 0 | default '')
    if $held != $notice.line {
        error make {msg: $"($variant)/qemu/COPYRIGHT.txt holds '($held)', not QEMU's notice"}
    }
    let qemu_toml: record = (open --raw ($optzst | path join 'qemu.package.toml') | from toml)
    let named: record = ($qemu_toml.copyright? | default {})
    let year: string = ($named.year? | default 0 | into string)
    if ($year != $notice.year) or (($named.owner? | default '') != $notice.owner) {
        error make {msg: $"($variant)/qemu.package.toml's [copyright] is not ($notice.year) ($notice.owner)"}
    }
    held-tar-version $qemu_toml ($SRC | path join 'pin' 'qemu.ver') $'($variant)/qemu.package.toml'
    let input: path = ($OUT | path join 'input')
    rm --recursive --force $input ($OUT | path join 'build.nuon')
    mkdir ($input | path join 'package')
    let own: path = ($input | path join 'tar' 'pinpen')
    ^install -D -m 0644 ($optzst | path join 'PINPEN.md') ($own | path join 'PINPEN.md')
    for file in ['LICENSE-AGPL-3.txt' 'DEED-AGPL-3.txt' 'COPYRIGHT.txt'] {
        ^install -D -m 0644 ($SRC | path join $file) ($own | path join 'doc' 'legal' $file)
    }
    ^install -D -m 0644 ($optzst | path join 'INSTALL.md') ($own | path join 'doc' 'INSTALL.md')
    let tar_root: path = ($input | path join 'tar' 'qemu')
    let tree: path = ($tar_root | path join 'qemu')
    mkdir $tree
    ^cp -a $'($installed)/.' $'($tree)/'
    # A firmware or vhost-user descriptor names absolute host paths by its
    # format, which an install that moves can't keep; their images and
    # programs are taken by path. QEMU's desktop entry is a system install's
    # launcher, which no QEMU program reads. QEMU's install lays the
    # firmware's two license texts beside its images, which no license text
    # in the tree leaves out.
    rm --recursive --force ...[
        ($tree | path join 'share' 'qemu' 'firmware')
        ($tree | path join 'share' 'qemu' 'vhost-user')
        ($tree | path join 'share' 'applications')
        ($tree | path join 'share' 'qemu' 'edk2-licenses.txt')
        ($tree | path join 'share' 'qemu' 'hexagon-hypervisor-license.txt')
    ]
    lay-firmware-tars $input $tree $optzst $firmware
    # QEMU's licensing's sources, which optzst keeps in package.tar and lays
    # out nowhere.
    let legal: path = ($tree | path join 'share' 'doc' 'qemu')
    ^install -D -m 0644 ($qemu | path join 'COPYING') ($legal | path join 'COPYING')
    ^install -D -m 0644 $copyright ($legal | path join 'COPYRIGHT.txt')
    let sources: list<string> = (
        [($qemu_toml.license?.source? | default '') ($qemu_toml.copyright?.source? | default '')]
        | where {|source| $source starts-with 'qemu.tar:' }
        | each {|source| $source | str replace 'qemu.tar:' '' }
    )
    held-tar-tree $tar_root 'qemu' $sources
    let all_dep_files: list<string> = ($built.files | each {|dep| $dep.files } | flatten)
    let wanted: list<string> = (if ($all_dep_files | is-empty) { [] } else {
        dep-sonames $tree $built.prefix $all_dep_files
    })
    for dep in $built.files {
        lay-dep-tar $input $optzst $built.prefix $dep $wanted
    }
    let tomls: list<string> = (['package.toml' 'qemu.package.toml'] ++ ($firmware ++ $dep_tars | each {|tar| $'($tar).package.toml' }))
    for toml in $tomls {
        ^install -m 0644 ($optzst | path join $toml) ($input | path join 'package' $toml)
    }
    $"platform = \"linux\"\narch = \"($arch)\"\n" | save --raw --force ($input | path join 'package' 'target.toml')
    {name: 'pinpen', semver: $semver, os: 'linux', arch: $arch}
    | to nuon
    | save --raw --force ($OUT | path join 'build.nuon')
}

# The firmware tars' names, a list of build/linux/firmware/ each but qemu.list,
# which holds what stays in qemu.tar, in name order.
def firmware-tars []: nothing -> list<string> {
    glob ($SRC | path join 'build' 'linux' 'firmware' '*.list')
    | each {|list| $list | path parse | get stem }
    | where {|tar| $tar != 'qemu' }
    | sort
}

# QEMU's firmware images moved out of qemu.tar's tree, each into its project's
# tar at the same path under ./qemu/share/qemu/, as its list of
# build/linux/firmware/ names it, every file there held by one line of one
# list, qemu.list's staying in qemu.tar, a line naming a file or a directory
# whole; and each tar's license text from the variant's <tar>/ under
# qemu/share/doc/<name>/, its toml's source, which optzst keeps in package.tar
# and lays out nowhere.
def lay-firmware-tars [
    input: path
    tree: path         # qemu.tar's ./qemu/
    optzst: path       # the variant's pkg/optzst/<family>/
    tars: list<string> # the firmware tars, in name order
]: nothing -> nothing {
    let variant: string = $'pkg/optzst/($optzst | path basename)'
    let share: path = ($tree | path join 'share' 'qemu')
    let lists: path = ($SRC | path join 'build' 'linux' 'firmware')
    let lines: table<tar: string, path: string> = (
        ['qemu'] ++ $tars
        | each {|tar| listed ($lists | path join $'($tar).list') | each {|line| {tar: $tar, path: ($line | str trim)} } }
        | flatten
    )
    let twice: list<string> = ($lines | get path | uniq --repeated)
    if ($twice | is-not-empty) {
        error make {msg: $"build/linux/firmware/ lists ($twice | str join ', ') more than once"}
    }
    for line in $lines {
        let held: path = ($share | path join $line.path)
        if not ($held | path exists) {
            error make {msg: $"($line.tar).list names share/qemu/($line.path), which QEMU's install lacks"}
        }
        if ($line.tar != 'qemu') and (($held | path type) != 'file') {
            error make {msg: $'($line.tar).list names share/qemu/($line.path), which is no file'}
        }
    }
    let unlisted: list<string> = (
        glob ($share | path join '**' '*') --no-dir
        | each {|file| relative $file $share }
        | where {|file| not ($lines | any {|line| ($file == $line.path) or ($file starts-with $'($line.path)/') }) }
        | sort
    )
    if ($unlisted | is-not-empty) {
        error make {msg: $"share/qemu/ holds ($unlisted | str join ', '), which no list of build/linux/firmware/ names"}
    }
    for tar in $tars {
        let tar_root: path = ($input | path join 'tar' $tar)
        let images: list<string> = ($lines | where tar == $tar | get path)
        for image in $images {
            let moved: path = ($tar_root | path join 'qemu' 'share' 'qemu' $image)
            mkdir ($moved | path dirname)
            mv ($share | path join $image) $moved
        }
        let toml_file: path = ($optzst | path join $'($tar).package.toml')
        if not ($toml_file | path exists) {
            error make {msg: $'($variant)/ holds no ($tar).package.toml, which ($tar).tar takes'}
        }
        let toml: record = (open --raw $toml_file | from toml)
        let sources: list<string> = (
            [($toml.license?.source? | default '') ($toml.copyright?.source? | default '')]
            | where {|source| $source starts-with $'($tar).tar:' }
            | each {|source| $source | str replace $'($tar).tar:' '' }
        )
        if ($sources | is-empty) {
            error make {msg: $'($tar).package.toml names no license text in ($tar).tar'}
        }
        for source in $sources {
            let text: path = ($optzst | path join $tar ($source | path basename))
            if not ($text | path exists) {
                error make {msg: $'($variant)/($tar)/ holds no ($source | path basename), which ($tar).package.toml names'}
            }
            ^install -D -m 0644 $text ($tar_root | path join $source)
        }
        held-tar-tree $tar_root $tar $sources
        print $'build: ($tar).tar laid out, (counted ($images | length) "image" "images")'
    }
}

# A count with its noun, the singular for one.
def counted [count: int, one: string, many: string]: nothing -> string {
    if $count == 1 { $'1 ($one)' } else { $'($count) ($many)' }
}

# A tar's tree held to what Pin Pen ships and optzst takes: nothing named for a
# license but its toml's sources, which optzst keeps in package.tar; files at
# 0755 or 0644 and directories at 0755; and links at or below their own
# directories alone.
def held-tar-tree [tar_root: path, tar: string, sources: list<string>]: nothing -> nothing {
    let named: list<string> = (
        glob ($tar_root | path join '**' '*') --no-dir
        | each {|file| relative $file $tar_root }
        | where {|file| (($file | path basename) =~ '(?i)(licen[cs]e|copying|copyright|notice)') and ($file not-in $sources) }
    )
    if ($named | is-not-empty) {
        error make {msg: $"($tar).tar lays out license texts: ($named | str join ', ')"}
    }
    ^find $tar_root -type d -exec chmod 0755 '{}' '+'
    ^find $tar_root -type f -perm /111 -exec chmod 0755 '{}' '+'
    ^find $tar_root -type f '!' -perm /111 -exec chmod 0644 '{}' '+'
    for link in (^find $tar_root -type l | lines) {
        let target: string = (^readlink $link | str trim)
        if ($target starts-with '/') or ($target | str contains '..') {
            error make {msg: $'($tar).tar holds a link optzst refuses: (relative $link $tar_root) -> ($target)'}
        }
    }
}

# A file's own NEEDED entries.
def needed [file: path]: nothing -> list<string> {
    ^readelf -d $file
    | complete
    | get stdout
    | lines
    | parse --regex '\(NEEDED\).*\[(?<name>.+)\]'
    | get name
}

# A dep file's path under the prefix's libraries, lib64/, lib/, and
# lib/x86_64-linux-gnu/ folded into one lib/; a file outside them keeps its
# path from the prefix.
def dep-rest [file: path, prefix: path]: nothing -> string {
    relative $file $prefix
    | str replace --regex '^lib/x86_64-linux-gnu/' ''
    | str replace --regex '^lib(64)?/' ''
}

# Whether a dep file is a shared object by its name.
def is-shared-object [file: path]: nothing -> bool {
    ($file | path basename) =~ '\.so(\.[0-9]+)*$'
}

# Whether a dep file is a plugin: a shared object in a directory of the
# prefix's libraries, which its library opens by name, never by a NEEDED entry.
def is-dep-plugin [file: path, prefix: path]: nothing -> bool {
    let rest: string = (dep-rest $file $prefix)
    (
        (is-shared-object $file)
        and ($rest != (relative $file $prefix))
        and ($rest | str contains '/')
        and (($file | path type) == 'file')
    )
}

# The sonames the package loads from its deps: those QEMU's programs and
# modules and the deps' plugins name in their NEEDED entries, and in turn those
# each such dep object names, to a fixed point.
def dep-sonames [tree: path, prefix: path, files: list<string>]: nothing -> list<string> {
    let own: list<path> = (
        (glob ($tree | path join 'bin' '*'))
        ++ (glob ($tree | path join 'libexec' '*'))
        ++ (glob ($tree | path join 'lib' 'qemu' '*.so'))
        | where {|file| is-elf $file }
    )
    let plugins: list<path> = ($files | where {|file| is-dep-plugin $file $prefix })
    mut wanted: list<string> = ($own ++ $plugins | each {|file| needed $file } | flatten | uniq)
    mut walked: list<string> = []
    loop {
        let seen: list<string> = $walked
        let next: list<string> = ($wanted | where {|name| $name not-in $seen })
        if ($next | is-empty) { break }
        for name in $next {
            $walked = ($walked | append $name)
            for file in ($files | where {|file| ($file | path basename) == $name }) {
                $wanted = ($wanted | append (needed ($file | path expand)) | uniq)
            }
        }
    }
    $wanted
}

# A tar sourced apart from Pin Pen names its project in its toml, its version
# the semver of its pin's or dep's .ver, a two-part one given its .0, so a
# repin can't leave a tar naming an older version.
def held-tar-version [toml: record, ver: path, named: string]: nothing -> nothing {
    let given: string = (open --raw $ver | str trim)
    let pinned: string = (if ($given | split row '.' | length) == 2 { $'($given).0' } else { $given })
    let version: string = ($toml.version? | default '')
    if $version != $pinned {
        error make {msg: $"($named) names version '($version)', where ($ver | path basename) pins ($pinned)"}
    }
}

# A dep's tar's name, qemu-<dep>, named as optzst names a package, which
# holds no _: the dep's _ written -, as optzst writes an os's and an arch's.
def dep-tar-name [dep: string]: nothing -> string {
    $'qemu-($dep | str replace --all "_" "-")'
}

# A dep's tar, qemu-<dep>, laid over qemu.tar's ./qemu/lib/: the shared
# objects the package loads from it, each soname something names with the
# file it links to, and its plugin directory, which it opens by name, its
# lib64/, lib/, and lib/x86_64-linux-gnu/ folded into lib/; and its license
# text from its submodule under qemu/share/doc/<dep>/, its toml's source,
# which optzst keeps in package.tar and lays out nowhere. Development links
# and libraries nothing loads are left out.
def lay-dep-tar [
    input: path
    optzst: path
    prefix: path
    dep: record<dep: string, files: list<string>>
    wanted: list<string> # the sonames the package loads from its deps
]: nothing -> nothing {
    let tar: string = (dep-tar-name $dep.dep)
    let tar_root: path = ($input | path join 'tar' $tar)
    let lib: path = ($tar_root | path join 'qemu' 'lib')
    let canonical: path = ($prefix | path expand)
    mut laid: int = 0
    for file in ($dep.files | sort) {
        if not (is-shared-object $file) { continue }
        let rest: string = (dep-rest $file $prefix)
        if ($rest == (relative $file $prefix)) {
            error make {msg: $'dep/($dep.dep) installed ($rest) outside the prefix''s libraries'}
        }
        let plugin: bool = (is-dep-plugin $file $prefix)
        if (not $plugin) and (($file | path basename) not-in $wanted) { continue }
        mkdir ($lib | path join $rest | path dirname)
        if ($file | path type) == 'symlink' {
            # The soname links straight to its file beside it, as optzst
            # requires a link to name a file of its own tar.
            let real: path = ($file | path expand)
            let real_rest: string = (dep-rest $real $canonical)
            if ($real_rest | path dirname) != ($rest | path dirname) {
                error make {msg: $'dep/($dep.dep) links ($rest) to ($real_rest), outside its directory'}
            }
            ^cp -a $real ($lib | path join $real_rest)
            ^ln -sfn ($real | path basename) ($lib | path join $rest)
        } else {
            ^cp -a $file ($lib | path join $rest)
        }
        $laid += 1
    }
    if $laid == 0 {
        error make {msg: $'dep/($dep.dep) installed no shared object the package loads'}
    }
    for link in (^find $tar_root -type l | lines) {
        let target: string = (^readlink $link | str trim)
        let named: path = ($link | path dirname | path join $target)
        if ($target | str contains '/') or (($named | path type) != 'file') {
            error make {msg: $'($tar).tar holds a link optzst refuses: (relative $link $tar_root) -> ($target)'}
        }
    }
    let toml: record = (open --raw ($optzst | path join $'($tar).package.toml') | from toml)
    held-tar-version $toml ($SRC | path join 'dep' $'($dep.dep).ver') $'($tar).package.toml'
    let sources: list<string> = (
        [($toml.license?.source? | default '') ($toml.copyright?.source? | default '')]
        | where {|source| $source starts-with $'($tar).tar:' }
        | each {|source| $source | str replace $'($tar).tar:' '' }
    )
    if ($sources | is-empty) {
        error make {msg: $'($tar).package.toml names no license text in ($tar).tar'}
    }
    for source in $sources {
        ^install -D -m 0644 ($SRC | path join 'dep' $dep.dep ($source | path basename)) ($tar_root | path join $source)
    }
    let named: list<string> = (
        glob ($tar_root | path join '**' '*') --no-dir
        | each {|file| relative $file $tar_root }
        | where {|file| (($file | path basename) =~ '(?i)(licen[cs]e|copying|copyright|notice)') and ($file not-in $sources) }
    )
    if ($named | is-not-empty) {
        error make {msg: $"($tar).tar lays out license texts: ($named | str join ', ')"}
    }
    ^find $tar_root -type d -exec chmod 0755 '{}' '+'
    ^find $tar_root -type f -perm /111 -exec chmod 0755 '{}' '+'
    ^find $tar_root -type f '!' -perm /111 -exec chmod 0644 '{}' '+'
    print $'build: ($tar).tar laid out, (counted $laid "shared object" "shared objects")'
}

# Each system emulator, tool, and helper answers its version, OpenSBI boots
# under TCG from the tree's own firmware, the quiet image runs SBI_PAYLOAD
# with nothing of its own on the UART, and the user-mode emulators, static
# and dynamic, run the base's own /bin/true; the failures are the answer.
def runs-programs [tree: path]: nothing -> list<string> {
    mut failed: list<string> = []
    let helpers: list<string> = (
        ['qemu-img' 'qemu-io' 'qemu-nbd' 'qemu-storage-daemon' 'qemu-ga' 'qemu-pr-helper']
        | each {|name| $tree | path join 'bin' $name }
    )
    for file in ((glob ($tree | path join 'bin' 'qemu-system-*') | sort) ++ $helpers) {
        if not (succeeds $file ['--version']) {
            $failed = ($failed | append $'(relative $file $tree) answers no version')
        }
    }
    let riscv: path = ($tree | path join 'bin' 'qemu-system-riscv64')
    let boot: record<stdout: string, stderr: string, exit_code: int> = (
        try {
            (
                ^timeout 30 $riscv '-M' 'virt' '-m' '256M' '-bios' 'default'
                    '-display' 'none' '-serial' 'stdio' '-monitor' 'none'
                | complete
            )
        } catch {
            {stdout: '', stderr: 'qemu-system-riscv64 did not start', exit_code: 1}
        }
    )
    let said: string = ($boot.stdout + $boot.stderr)
    if not ($said | str contains 'OpenSBI v') {
        $failed = ($failed | append $'OpenSBI did not boot under TCG: ($said | str substring 0..400)')
    }
    # The payload writes Q through SBI's debug console and shuts down through
    # its system reset, so the UART holds Q alone and QEMU exits 0.
    let payload: path = (mktemp --tmpdir 'pinpen-sbi-XXXXXX')
    $SBI_PAYLOAD | str join | decode hex | save --force $payload
    let quiet: record<stdout: string, stderr: string, exit_code: int> = (
        try {
            (
                ^timeout 30 $riscv '-M' 'virt' '-m' '256M'
                    '-bios' ($tree | path join 'share' 'qemu' $QUIET_OPENSBI)
                    '-kernel' $payload
                    '-display' 'none' '-serial' 'stdio' '-monitor' 'none'
                | complete
            )
        } catch {
            {stdout: '', stderr: 'qemu-system-riscv64 did not start', exit_code: 1}
        }
    )
    rm $payload
    if $quiet.exit_code != 0 or $quiet.stdout != 'Q' {
        let quiet_said: string = ($quiet.stdout + $quiet.stderr | str substring 0..400)
        $failed = ($failed | append $"the quiet OpenSBI's payload exited ($quiet.exit_code) with '($quiet_said)', not Q alone")
    }
    let machine: string = (^uname -m | str trim)
    for emulator in [$'qemu-($machine)' $'qemu-($machine)-static'] {
        if not (succeeds ($tree | path join 'bin' $emulator) ['/bin/true']) {
            $failed = ($failed | append $'($emulator) did not run /bin/true')
        }
    }
    $failed
}

# QEMU loads every module but the block modules, which only a drive's use
# loads: the display, audio, and chardev help of qemu-system-x86_64 and the
# device help of every system emulator, a module bound to a target loading in
# its own, each run under the loader's trace of the modules it initializes.
# The failures are the answer.
def runs-modules [tree: path]: nothing -> list<string> {
    mut failed: list<string> = []
    mut loaded: list<string> = []
    let x86: path = ($tree | path join 'bin' 'qemu-system-x86_64')
    let asks: list<record<program: path, args: list<string>>> = (
        ([['-display' 'help'] ['-audiodev' 'help'] ['-chardev' 'help']] | each {|args| {program: $x86, args: $args} })
        ++ (glob ($tree | path join 'bin' 'qemu-system-*') | sort | each {|emulator| {program: $emulator, args: ['-device' 'help']} })
    )
    for ask in $asks {
        let run: string = $"($ask.program | path basename) ($ask.args | str join ' ')"
        let ran: record<stdout: string, stderr: string, exit_code: int> = (
            try {
                with-env {LD_DEBUG: 'files'} { ^$ask.program ...$ask.args | complete }
            } catch {
                {stdout: '', stderr: 'did not start', exit_code: 1}
            }
        )
        let said: list<string> = ($ran.stdout + $ran.stderr | lines)
        if $ran.exit_code != 0 {
            $failed = ($failed | append $'($run) exited ($ran.exit_code): ($said | last 3 | str join "; ")')
        }
        for line in ($said | where {|line| $line =~ '(?i)(failed to (open|initialize) module|error trying to access)' }) {
            $failed = ($failed | append $'($run): ($line | str trim)')
        }
        $loaded = (
            $loaded
            | append ($said | parse --regex 'calling init: (?<path>\S+/lib/qemu/[^/\s]+\.so)' | each {|row| $row.path | path basename })
            | uniq
        )
    }
    let modules: list<string> = (
        glob ($tree | path join 'lib' 'qemu' '*.so')
        | each {|module| $module | path basename }
        | where {|module| not ($module starts-with 'block-') }
        | sort
    )
    for module in $modules {
        if $module not-in $loaded {
            $failed = ($failed | append $'lib/qemu/($module) was never loaded')
        }
    }
    $failed | uniq
}

# Whether a program, run with its arguments, exits 0.
def succeeds [program: path, args: list<string>]: nothing -> bool {
    try { (^$program ...$args | complete).exit_code == 0 } catch { false }
}

# Each failure printed, then refused as one error.
def refuse [failed: list<string>]: nothing -> nothing {
    if ($failed | is-not-empty) {
        for failure in $failed {
            print --stderr $'check: ($failure)'
        }
        error make {msg: $'($failed | length) checks failed'}
    }
}

# The verbs, when called with none.
export def main [] { help main }
