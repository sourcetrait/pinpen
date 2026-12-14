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

# The system's set: the GPU's stack and the audio servers' client libraries.
const SYSTEM_SET: string = '^lib(GL|EGL|GLX|GLdispatch|OpenGL|GLESv1_CM|GLESv2|gbm|glapi|drm(_[a-z0-9]+)?|pipewire-0\.3|jack)\.so(\.|$)'

# The programs whose whole work is the GPU's, which alone may link the set.
const GPU_PROGRAMS: list<string> = ['libexec/vhost-user-gpu']

# The files a build needs in Pin Pen.
const NEEDED: list<string> = [
    'VERSION' 'LICENSE-AGPL-3.txt' 'DEED-AGPL-3.txt' 'COPYRIGHT.txt'
    'pin/qemu.ver' 'pin/qemu/configure' 'build/build.nu'
    'build/linux/Containerfile' 'build/linux/configure/common.list'
    'pkg/optzst/PINPEN.md' 'pkg/optzst/package.toml'
    'pkg/optzst/qemu.package.toml'
]

# The archives the static user-mode emulators link in.
const STATIC_ARCHIVES: list<string> = ['libc.a' 'libglib-2.0.a' 'libpcre2-8.a' 'libz.a']

# The package's arch for each machine's.
const ARCHES: record<x86_64: string, aarch64: string, riscv64: string> = {
    x86_64: 'x86-64'
    aarch64: 'aarch64'
    riscv64: 'riscv64'
}

# A file named for a license, and a file of code that only mentions one.
const LICENSE_NAMED: string = '(?i)(copying|licen[cs]e|copyright|notice)'
const LICENSE_CODE: string = '\.(spec|patch|[ch]|cc|cpp|py|rs|go|js|sh|pl|m4|am|in)$'

# Arch's packaging repositories, and its source tarballs, makepkg --allsource's.
const ARCH_PACKAGING: string = 'https://gitlab.archlinux.org/archlinux/packaging/packages'
const ARCH_SOURCES: string = 'https://sources.archlinux.org/sources/packages'

# A source bsdtar unpacks.
const ARCHIVE: string = '\.(tar(\.(gz|bz2|xz|zst|lz|lzma))?|tgz|tbz2?|txz|zip)$'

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
            # Docs installed too: a package's license texts may be its docs.
            ^dnf install -y --setopt=tsflags= ...$packages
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
    let pinpen_md: string = (open --raw ($SRC | path join 'pkg' 'optzst' 'PINPEN.md'))
    if not ($pinpen_md | str contains $'QEMU ($version),') {
        error make {msg: $"pkg/optzst/PINPEN.md names no QEMU ($version), pin/qemu.ver's"}
    }
    let machine: string = (^uname -m | str trim)
    let arch: string = ($ARCHES | get -o $machine | default '')
    if $arch == '' {
        error make {msg: $'no package for ($machine)'}
    }
    let family: string = (family)
    let libc: string = (if $family == 'ubuntu' { 'libc6' } else { 'glibc' })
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
    let installed: path = (build-qemu $qemu $args $static $jobs $links)
    let notice: record<line: string, year: string, owner: string> = (
        held-version $qemu $installed $version
    )
    held-tracing $installed
    let carried: list<string> = (carry-libraries $installed $family $libc)
    let packages: list<string> = (
        $carried ++ (static-packages $family) | uniq | sort
    )
    lay-licenses $installed $packages $family
    lay-input $qemu $installed $semver $arch $notice
    print $"build: pinpen ($semver)'s input laid out for linux ($arch), QEMU ($version) in it"
}

# A built QEMU tree held to running in a container of its base, none of
# QEMU's packages in it: bare on the base alone, system given check/'s list
# of the system's own libraries first.
export def "main linux check" [
    tree: path   # QEMU's installed ./qemu/, read-only
    mode: string # bare or system
]: nothing -> nothing {
    if $mode not-in ['bare' 'system'] {
        error make {msg: $'check takes bare or system, not ($mode)'}
    }
    let tree: path = ($tree | path expand --strict)
    if $mode == 'system' {
        main linux setup ($HERE | path join 'linux' 'check')
    }
    mut failed: list<string> = []
    let programs: list<path> = (
        (glob ($tree | path join 'bin' '*') | sort)
        ++ (glob ($tree | path join 'libexec' '*') | sort)
    )
    for file in $programs {
        if not (is-elf $file) { continue }
        let relative: string = (relative $file $tree)
        for name in (missing $file) {
            if ($relative in $GPU_PROGRAMS) and ($name =~ $SYSTEM_SET) { continue }
            $failed = ($failed | append $'($relative) lacks ($name)')
        }
    }
    let modules: list<path> = (glob ($tree | path join 'lib' 'qemu' '*.so') | sort)
    if ($modules | is-empty) {
        $failed = ($failed | append 'the tree holds no module')
    }
    for file in $modules {
        for name in (missing $file) {
            if ($mode == 'bare') and ($name =~ $SYSTEM_SET) { continue }
            $failed = ($failed | append $'(relative $file $tree) lacks ($name)')
        }
    }
    refuse $failed
    print $'check: every library found, ($mode)'
    let ran: list<string> = (if $mode == 'bare' { runs-bare $tree } else { runs-system $tree })
    refuse $ran
    print $'check: the tree runs on its base, ($mode)'
}

# The image built on the base, the pins built in it, and the tree checked in
# a container of the bare base, then in one given the system's set.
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
    let tree: path = ($out | path join 'input' 'tar' 'qemu' 'qemu')
    let checks: list<string> = ($mounts ++ ['--volume' $'($tree):($PREFIX):ro,Z'])
    for mode in ['bare' 'system'] {
        ^podman run '--rm' '--init' ...$checks $run.base $NU $script 'linux' 'check' $PREFIX $mode
    }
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

# The libraries a file links, each soname with the path the loader takes it
# from, by the loader's own walk.
def linked [file: path, root: path]: nothing -> list<record<name: string, path: string>> {
    mut found: list<record<name: string, path: string>> = []
    for line in (^ldd $file | lines) {
        let words: list<string> = ($line | str trim | split row --regex '\s+')
        if (($words | get -o 1) == '=>') and (($words | length) >= 3) {
            if $words.2 == 'not' {
                error make {msg: $'(relative $file $root) links ($words.0), which no library on the base is'}
            }
            $found = ($found | append {name: $words.0, path: $words.2})
        } else if ($words.0 | str starts-with '/') {
            # The dynamic loader, which ldd names by its path alone.
            $found = ($found | append {name: ($words.0 | path basename), path: $words.0})
        }
    }
    $found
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

# A file's own NEEDED entries.
def needed [file: path]: nothing -> list<string> {
    ^readelf -d $file
    | complete
    | get stdout
    | lines
    | parse --regex '\(NEEDED\).*\[(?<name>.+)\]'
    | get name
}

# The package a file comes from, its link followed.
def package-of [file: path, family: string]: nothing -> string {
    let real: path = ($file | path expand --strict)
    let owner: string = (match $family {
        'fedora' => (first-line (^rpm -qf --queryformat '%{NAME}\n' $real | complete))
        'arch' => (first-line (^pacman -Qqo $real | complete))
        _ => (dpkg-owner $real $file)
    })
    if $owner == '' {
        error make {msg: $'no package holds ($file)'}
    }
    $owner
}

# A finished command's first line of output, empty where it failed.
def first-line [said: record<stdout: string, stderr: string, exit_code: int>]: nothing -> string {
    if $said.exit_code != 0 { return '' }
    $said.stdout | lines | get -o 0 | default ''
}

# A file's Debian package by its real path or the path given: a diversion's
# lines come first, and the owner's reads `package: path`.
def dpkg-owner [real: path, given: path]: nothing -> string {
    for found in [$real $given] {
        let said = (^dpkg -S $found | complete)
        if $said.exit_code == 0 {
            let owner = ($said.stdout | lines | where {|line| not ($line starts-with 'diversion by ') } | get -o 0)
            if $owner != null {
                return ($owner | split row ':' | first)
            }
        }
    }
    ''
}

# Every program's and module's dynamic closure carried into lib/, but glibc's
# own libraries and the system's set, which only a module may link; each run
# path set, and the whole closure held to the tree. The carried libraries'
# packages are the answer.
def carry-libraries [installed: path, family: string, libc: string]: nothing -> list<string> {
    let programs: list<path> = (
        (glob ($installed | path join 'bin' '*') | sort)
        ++ (glob ($installed | path join 'libexec' '*') | sort)
        | where {|file| (is-elf $file) and (needed $file | is-not-empty) }
    )
    let modules: list<path> = (glob ($installed | path join 'lib' 'qemu' '*.so') | sort)
    if ($programs | is-empty) or ($modules | is-empty) {
        error make {msg: $'the install holds ($programs | length) programs and ($modules | length) modules'}
    }
    for file in $programs {
        let relative: string = (relative $file $installed)
        if $relative in $GPU_PROGRAMS { continue }
        for library in (linked $file $installed) {
            if $library.name =~ $SYSTEM_SET {
                error make {msg: $"($relative) links ($library.name), the system's own, which only a module may"}
            }
        }
    }
    mut state: record<carried: list<record<key: string, path: string>>, packages: list<string>, libc: list<string>> = {
        carried: []
        packages: []
        libc: []
    }
    for file in ($programs ++ $modules) {
        $state = (carry $state $file $installed $family $libc)
    }
    $state = (carry-opened $state $installed $family $libc)
    for entry in $state.carried {
        ^install -D -m 0755 $entry.path ($installed | path join 'lib' $entry.key)
        let check: path = ($entry.path | str replace --regex '\.so$' '.chk')
        if ($entry.key | str ends-with '.so') and ($check | path exists) {
            let into: string = ($entry.key | str replace --regex '\.so$' '.chk')
            ^install -D -m 0644 $check ($installed | path join 'lib' $into)
        }
    }
    for file in $programs {
        ^patchelf --set-rpath '$ORIGIN/../lib' $file
    }
    for file in $modules {
        ^patchelf --set-rpath '$ORIGIN/..' $file
    }
    for entry in $state.carried {
        let rpath: string = (if ($entry.key | str contains '/') { '$ORIGIN:$ORIGIN/..' } else { '$ORIGIN' })
        ^patchelf --set-rpath $rpath ($installed | path join 'lib' $entry.key)
    }
    # Each program's, module's, and carried library's own NEEDED entries now
    # come from the tree, but glibc's and the system's set; the loader names a
    # library by the run path it took, so each path is resolved first.
    let tree_lib: path = ($installed | path join 'lib' | path expand --strict)
    let carried_files: list<path> = ($state.carried | each {|entry| $installed | path join 'lib' $entry.key })
    for file in ($programs ++ $modules ++ $carried_files) {
        let where: list<record<name: string, path: string>> = (linked $file $installed)
        for name in (needed $file) {
            if $name =~ $SYSTEM_SET { continue }
            let found: list<string> = ($where | where name == $name | each {|row| $row.path })
            if ($found | is-empty) {
                error make {msg: $'(relative $file $installed) needs ($name), which the loader found nowhere'}
            }
            let real: path = ($found | first | path expand --strict)
            if ($real | str starts-with $'($tree_lib)/') { continue }
            if (package-of $real $family) != $libc {
                error make {msg: $'(relative $file $installed) takes ($name) from ($real), outside the tree'}
            }
        }
    }
    print $'build: ($state.carried | length) libraries carried from ($state.packages | length) packages'
    $state.packages
}

# A file's libraries walked down their own NEEDED entries, never into the
# system's set or glibc's own, by the path the loader's walk from the file
# gave each, each carried with its package recorded.
def carry [
    state: record<carried: list<record<key: string, path: string>>, packages: list<string>, libc: list<string>>
    file: path
    installed: path
    family: string
    libc: string
]: nothing -> record<carried: list<record<key: string, path: string>>, packages: list<string>, libc: list<string>> {
    let where: list<record<name: string, path: string>> = (linked $file $installed)
    mut carried: list<record<key: string, path: string>> = $state.carried
    mut packages: list<string> = $state.packages
    mut skipped: list<string> = $state.libc
    mut queue: list<path> = [$file]
    while ($queue | is-not-empty) {
        let current: path = ($queue | first)
        $queue = ($queue | skip 1)
        for name in (needed $current) {
            if ($name =~ $SYSTEM_SET) or ($name in $skipped) { continue }
            if ($carried | where key == $name | is-not-empty) { continue }
            let found: list<string> = ($where | where name == $name | each {|row| $row.path })
            if ($found | is-empty) {
                error make {msg: $'(relative $current $installed) needs ($name), which the loader found nowhere'}
            }
            let path: path = ($found | first)
            let package: string = (package-of $path $family)
            if $package == $libc {
                $skipped = ($skipped | append $name)
                continue
            }
            $carried = ($carried | append {key: $name, path: ($path | path expand --strict)})
            $packages = ($packages | append $package | uniq)
            $queue = ($queue | append $path)
        }
    }
    {carried: $carried, packages: $packages, libc: $skipped}
}

# The libraries a carried one opens by name, which no NEEDED entry names, each
# carried under lib/ at its place beside the opener: SDL3 for sdl2-compat,
# NSS's softoken and freebl for libcacard's NSS, and libvdeplug's plugins.
def carry-opened [
    state: record<carried: list<record<key: string, path: string>>, packages: list<string>, libc: list<string>>
    installed: path
    family: string
    libc: string
]: nothing -> record<carried: list<record<key: string, path: string>>, packages: list<string>, libc: list<string>> {
    mut opened: record<carried: list<record<key: string, path: string>>, packages: list<string>, libc: list<string>> = $state
    let sdl2: list<string> = ($opened.carried | where key == 'libSDL2-2.0.so.0' | each {|entry| $entry.path })
    if ($sdl2 | is-not-empty) and ((^grep -qaF 'libSDL3.so.0' ($sdl2 | first) | complete).exit_code == 0) {
        let found: list<string> = (
            ^ldconfig -p
            | lines
            | parse --regex '^\s*libSDL3\.so\.0 \(.*\) => (?<path>.+)$'
            | get path
        )
        if ($found | is-empty) {
            error make {msg: 'sdl2-compat opens libSDL3.so.0, which the base lacks'}
        }
        $opened = (open-carry $opened ($found | first) '' $installed $family $libc)
    }
    let nss3: list<string> = ($opened.carried | where key == 'libnss3.so' | each {|entry| $entry.path })
    if ($nss3 | is-not-empty) {
        let nss: path = ($nss3 | first | path dirname)
        for place in ['' 'nss'] {
            for name in ['libsoftokn3.so' 'libfreeblpriv3.so' 'libfreebl3.so'] {
                let candidate: path = (if $place == '' { $nss | path join $name } else { $nss | path join $place $name })
                if ($candidate | path exists) and (($candidate | path expand | path type) == 'file') {
                    $opened = (open-carry $opened $candidate $place $installed $family $libc)
                }
            }
        }
        let softoken: list<record<key: string, path: string>> = (
            $opened.carried | where {|entry| $entry.key in ['libsoftokn3.so' 'nss/libsoftokn3.so'] }
        )
        if ($softoken | is-empty) {
            error make {msg: "libcacard's NSS opens libsoftokn3.so, which the base lacks beside it"}
        }
    }
    # libvdeplug opens its plugins from its own directory's vdeplug/.
    let vdeplug: list<string> = ($opened.carried | where key == 'libvdeplug.so.2' | each {|entry| $entry.path })
    if ($vdeplug | is-not-empty) {
        let plugins: list<path> = (
            glob ($vdeplug | first | path dirname | path join 'vdeplug' 'libvdeplug_*.so') | sort
        )
        if ($plugins | is-empty) {
            error make {msg: 'libvdeplug opens its plugins from its own vdeplug/, which the base lacks'}
        }
        for plugin in $plugins {
            $opened = (open-carry $opened $plugin 'vdeplug' $installed $family $libc)
        }
    }
    $opened
}

# A library opened by name carried at its place under lib/, then walked as a
# program's are.
def open-carry [
    state: record<carried: list<record<key: string, path: string>>, packages: list<string>, libc: list<string>>
    path: path
    place: string
    installed: path
    family: string
    libc: string
]: nothing -> record<carried: list<record<key: string, path: string>>, packages: list<string>, libc: list<string>> {
    let key: string = (if $place == '' { $path | path basename } else { $'($place)/($path | path basename)' })
    mut opened: record<carried: list<record<key: string, path: string>>, packages: list<string>, libc: list<string>> = $state
    if ($opened.carried | where key == $key | is-empty) {
        $opened.carried = ($opened.carried | append {key: $key, path: ($path | path expand --strict)})
        $opened.packages = ($opened.packages | append (package-of $path $family) | uniq)
    }
    carry $opened $path $installed $family $libc
}

# The packages the static emulators' archives come from.
def static-packages [family: string]: nothing -> list<string> {
    mut packages: list<string> = []
    for archive in $STATIC_ARCHIVES {
        let path: string = (^gcc $'-print-file-name=($archive)' | str trim)
        if $path == $archive {
            error make {msg: $"the static build's ($archive) is not on the base"}
        }
        $packages = ($packages | append (package-of $path $family))
    }
    $packages
}

# Each package a carried or statically linked library comes from lays its
# license texts in share/licenses/<package>/.
def lay-licenses [installed: path, packages: list<string>, family: string]: nothing -> nothing {
    let licenses: path = ($installed | path join 'share' 'licenses')
    for package in $packages {
        let texts: list<string> = (license-texts $package $family | uniq | sort)
        if ($texts | is-empty) {
            error make {msg: $'($package), which a carried or static library comes from, carries no license text'}
        }
        let into: path = ($licenses | path join $package)
        mkdir $into
        for text in $texts {
            ^install -m 0644 ($text | path expand --strict) ($into | path join ($text | path basename))
        }
    }
    print $'build: the license texts of ($packages | length) packages laid out'
}

# A package's license texts by its family's packaging.
def license-texts [package: string, family: string]: nothing -> list<string> {
    match $family {
        'fedora' => (fedora-license-texts $package)
        'ubuntu' => (existing [$'/usr/share/doc/($package)/copyright'])
        _ => (arch-license-texts $package)
    }
}

# A Fedora package's license texts: its own, then those of its source
# package's other packages, then their docs named for a license, then its
# upstream source's.
def fedora-license-texts [package: string]: nothing -> list<string> {
    let own: list<string> = (existing (^rpm -qL $package | complete | get stdout | lines))
    if ($own | is-not-empty) { return $own }
    let srpm: string = (^rpm -q --queryformat '%{SOURCERPM}' $package | complete | get stdout | str trim)
    let siblings: list<string> = (
        ^rpm -qa --queryformat '%{NAME} %{SOURCERPM}\n'
        | complete
        | get stdout
        | lines
        | parse '{name} {from}'
        | where from == $srpm
        | each {|row| $row.name }
    )
    let found: list<string> = (
        $siblings | each {|sibling| existing (^rpm -qL $sibling | complete | get stdout | lines) } | flatten
    )
    if ($found | is-not-empty) { return $found }
    let docs: list<string> = (
        $siblings
        | each {|sibling|
            ^rpm -qd $sibling
            | complete
            | get stdout
            | lines
            | where {|line| $line =~ '(?i)/[^/]*(copying|licen[cs]e|copyright|notice)[^/]*$' }
            | existing $in
        }
        | flatten
    )
    if ($docs | is-not-empty) { return $docs }
    source-licenses $srpm
}

# An Arch package's license texts: its files under /usr/share/licenses/, its
# docs named for a license, and the SPDX texts of the licenses it names; where
# these find none, its upstream source's.
def arch-license-texts [package: string]: nothing -> list<string> {
    let listed: list<string> = (
        ^pacman -Qql $package | complete | get stdout | lines | where {|line| not ($line ends-with '/') }
    )
    let own: list<string> = ($listed | where {|line| $line starts-with '/usr/share/licenses/' })
    let docs: list<string> = (
        $listed | where {|line| ($line starts-with '/usr/share/doc/') and (license-named $line) }
    )
    let field: string = (
        ^pacman -Qi $package
        | complete
        | get stdout
        | lines
        | parse --regex '^Licenses\s*:\s*(?<ids>.*)$'
        | get -o 0.ids
        | default ''
    )
    let spdx: list<string> = (
        $field
        | split row --regex '\s+'
        | each {|id| $id | str replace --all --regex '[()]' '' }
        | where {|id| $id not-in ['' 'AND' 'OR' 'WITH'] }
        | each {|id| $'/usr/share/licenses/spdx/($id).txt' }
    )
    let found: list<string> = ($own ++ (existing $docs) ++ (existing $spdx))
    if ($found | is-not-empty) { return $found }
    arch-source-licenses $package
}

# A file named for a license, and not code.
def license-named [file: string]: nothing -> bool {
    let base: string = ($file | path basename)
    ($base =~ $LICENSE_NAMED) and not ($base =~ $LICENSE_CODE)
}

# An Arch package's upstream license texts: the sources its packaging
# repository's .SRCINFO lists at the tag of its version, fetched and unpacked,
# Arch's source tarball giving any upstream fails to, then read as an upstream
# tree is.
def arch-source-licenses [package: string]: nothing -> list<string> {
    let version: string = (
        ^pacman -Q $package | complete | get stdout | str trim | split row ' ' | get -o 1 | default ''
    )
    let base: string = (arch-base $package $version)
    let dir: path = ($WORK | path join 'sources' $base)
    let tree: path = ($dir | path join 'tree')
    if not ($dir | path exists) {
        mkdir ($dir | path join 'fetched') $tree
        let failed: list<string> = (
            arch-sources $package $base $version | where {|source| not (arch-fetch $source $dir $tree) }
        )
        if ($failed | is-not-empty) { arch-allsource $package $base $version $failed $dir $tree }
    }
    let texts: list<string> = (tree-licenses $tree)
    if ($texts | is-empty) {
        error make {msg: $"($package)'s upstream source, ($base) ($version), holds no license text"}
    }
    $texts
}

# A package's base, which names its packaging repository: %BASE% in its entry
# in pacman's local database, else the package's own name.
def arch-base [package: string, version: string]: nothing -> string {
    let desc: path = ('/var/lib/pacman/local' | path join $'($package)-($version)' 'desc')
    if not ($desc | path exists) { return $package }
    let lines: list<string> = (open --raw $desc | lines)
    let at: int = ($lines | enumerate | where {|row| $row.item == '%BASE%' } | get -o 0.index | default (-1))
    if $at < 0 { $package } else { $lines | get ($at + 1) }
}

# The sources a package's .SRCINFO lists for this machine, at the tag of its
# version, the epoch's colon written as a dash, then at that tag without a
# fraction of its release, which Arch's RISC-V port adds to a rebuild.
def arch-sources [package: string, base: string, version: string]: nothing -> list<string> {
    let tag: string = ($version | str replace ':' '-')
    let tags: list<string> = ([$tag ($tag | str replace --regex '\.[0-9]+$' '')] | uniq)
    let srcinfo: string = (
        $tags
        | each {|candidate|
            let got = (
                try {
                    http get --raw --full --allow-errors $'($ARCH_PACKAGING)/($base)/-/raw/($candidate)/.SRCINFO'
                } catch {
                    {status: 0, body: ''}
                }
            )
            if $got.status != 200 {
                null
            } else if ($got.body | describe) == 'binary' {
                $got.body | decode utf-8
            } else {
                $got.body
            }
        }
        | compact
        | get -o 0
        | default ''
    )
    if $srcinfo == '' {
        let at: string = ($tags | str join ' or ')
        error make {msg: $"($package) has no .SRCINFO in Arch's packaging repository ($base) at ($at)"}
    }
    let machine: string = (^uname -m | str trim)
    $srcinfo
    | lines
    | parse --regex '^\s*source(?<arch>_[a-z0-9_]+)?\s*=\s*(?<src>.+)$'
    | where {|row| ($row.arch? | default '') in ['' $'_($machine)'] }
    | get src
    | each {|src| $src | str trim }
}

# One source fetched into the tree, true where it was: a git source cloned at
# its tag or commit, a URL fetched by curl and unpacked by bsdtar where it is
# an archive, and a file of the packaging repository passed over.
def arch-fetch [source: string, dir: path, tree: path]: nothing -> bool {
    let named: record<name: string, url: string> = (source-named $source)
    if ($named.url starts-with 'git+') {
        let git: record<repo: string, ref: string, dir: string> = (git-source $named)
        return ((git-at $git.repo $git.ref ($tree | path join $git.dir)) == 0)
    }
    if not ($named.url =~ '^(https?|ftp)://') { return true }
    let file: path = ($dir | path join 'fetched' (source-file $named))
    if (^curl -fsSL --retry 2 -o $file $named.url | complete | get exit_code) != 0 { return false }
    unpack $file $tree
}

# A source's `name::` and its URL.
def source-named [source: string]: nothing -> record<name: string, url: string> {
    let parts: list<string> = ($source | split row '::')
    {name: (if ($parts | length) > 1 { $parts | first } else { '' }), url: ($parts | last)}
}

# The file a fetched source is saved as: its `name::`, else its URL's last part.
def source-file [named: record<name: string, url: string>]: nothing -> string {
    if $named.name != '' { $named.name } else { $named.url | split row '?' | first | path basename }
}

# A git source's repository, its ref, `tag=` or `commit=`, and its directory,
# makepkg's `?signed` dropped from the fragment as from the URL.
def git-source [named: record<name: string, url: string>]: nothing -> record<repo: string, ref: string, dir: string> {
    let parts: list<string> = ($named.url | str replace 'git+' '' | split row '#')
    let repo: string = ($parts | first | str replace --regex '\?signed$' '')
    {
        repo: $repo
        ref: ($parts | get -o 1 | default '' | str replace --regex '\?signed$' '')
        dir: (if $named.name != '' { $named.name } else { $repo | path basename | str replace --regex '\.git$' '' })
    }
}

# A git repository cloned at a tag or a commit, its exit code.
def git-at [repo: string, ref: string, into: path]: nothing -> int {
    if ($ref starts-with 'tag=') {
        ^git clone --quiet --depth 1 --branch ($ref | str replace 'tag=' '') $repo $into | complete | get exit_code
    } else if ($ref starts-with 'commit=') {
        let cloned: int = (^git clone --quiet --no-checkout $repo $into | complete | get exit_code)
        if $cloned != 0 { return $cloned }
        ^git -C $into checkout --quiet ($ref | str replace 'commit=' '') | complete | get exit_code
    } else {
        ^git clone --quiet --depth 1 $repo $into | complete | get exit_code
    }
}

# A fetched file unpacked into the tree where it is an archive, else copied
# there; true where it was.
def unpack [file: path, tree: path]: nothing -> bool {
    if ($file =~ $ARCHIVE) {
        (^bsdtar -xf $file -C $tree | complete | get exit_code) == 0
    } else {
        cp $file $tree
        true
    }
}

# The sources upstream failed to give, taken from Arch's source tarball of the
# package, which holds each downloaded source: an archive as fetched and a git
# source as its bare copy, cloned at its tag or commit.
def arch-allsource [
    package: string      # the package
    base: string         # its base
    version: string      # its version
    failed: list<string> # the sources upstream failed to give
    dir: path            # where it is fetched
    tree: path           # where its sources unpack
]: nothing -> nothing {
    let file: path = ($dir | path join 'allsource.src.tar.gz')
    let url: string = $'($ARCH_SOURCES)/($base)-($version).src.tar.gz'
    if (^curl -fsSL --retry 2 -o $file $url | complete | get exit_code) != 0 {
        let sources: string = ($failed | str join ', ')
        error make {msg: $"($package)'s sources ($sources) failed, and Arch has no source tarball at ($url)"}
    }
    let copies: path = ($dir | path join 'allsource')
    mkdir $copies
    ^bsdtar -xf $file -C $copies
    let root: path = ($copies | path join $base)
    for source in $failed {
        let named: record<name: string, url: string> = (source-named $source)
        let ok: bool = (if ($named.url starts-with 'git+') {
            let git: record<repo: string, ref: string, dir: string> = (git-source $named)
            let copy: path = ($root | path join $git.dir)
            ($copy | path exists) and ((git-at $copy $git.ref ($tree | path join $git.dir)) == 0)
        } else {
            let copy: path = ($root | path join (source-file $named))
            ($copy | path exists) and (unpack $copy $tree)
        })
        if not $ok {
            error make {msg: $"($package)'s source ($source) failed upstream and in Arch's source tarball"}
        }
    }
}

# An upstream source tree's license texts: the files named for a license at its
# top three levels, code left out, and every file under a LICENSES directory.
def tree-licenses [tree: path]: nothing -> list<string> {
    let top: list<string> = (
        ['*' '*/*' '*/*/*']
        | each {|depth| glob ($tree | path join $depth) }
        | flatten
        | where {|file| (($file | path type) == 'file') and (license-named $file) }
        | sort
    )
    let under: list<string> = (
        glob ($tree | path join '**' 'LICENSES' '**' '*') | where {|file| ($file | path type) == 'file' } | sort
    )
    $top ++ $under
}

# The absolute paths given that are there, their links followed.
def existing [paths: list<string>]: nothing -> list<string> {
    $paths | where {|path| ($path starts-with '/') and ($path | path exists) }
}

# A Fedora source package's upstream license texts: the package fetched from
# the source repositories, each tarball in it unpacked, and the files named
# for a license at the top three levels or under a LICENSES directory.
def source-licenses [srpm: string]: nothing -> list<string> {
    let name: string = (
        $srpm
        | str replace --regex '\.src\.rpm$' ''
        | str replace --regex '-[^-]*$' ''
        | str replace --regex '-[^-]*$' ''
    )
    let dir: path = ($WORK | path join 'sources' $name)
    let tree: path = ($dir | path join 'tree')
    if not ($dir | path exists) {
        mkdir ($dir | path join 'srpm') $tree
        let fetched = (
            ^dnf download --source '--enablerepo=*-source' --destdir ($dir | path join 'srpm') $name
            | complete
        )
        if $fetched.exit_code != 0 {
            error make {msg: $'no source package for ($name) from the source repositories: ($fetched.stderr | str trim)'}
        }
        let package: path = (glob ($dir | path join 'srpm' '*.src.rpm') | first)
        # No owner is kept: the archives' owners are, outside the container,
        # IDs its user can't remove.
        do {
            cd $tree
            ^rpm2cpio $package | ^cpio -idm --quiet --no-preserve-owner
        }
        for tarball in (glob ($tree | path join '*.tar*')) {
            if ($tarball | path type) == 'file' {
                try { ^tar --no-same-owner -xf $tarball -C $tree }
            }
        }
    }
    tree-licenses $tree
}

# The package's input laid out in the out as optzst's create reads it:
# pinpen's tar with PINPEN.md and Pin Pen's licensing, qemu's with the tree and
# QEMU's licensing, package/'s configuration, and build.nuon beside it.
def lay-input [
    qemu: path
    installed: path
    semver: string
    arch: string
    notice: record<line: string, year: string, owner: string>
]: nothing -> nothing {
    let input: path = ($OUT | path join 'input')
    rm --recursive --force $input ($OUT | path join 'build.nuon')
    mkdir ($input | path join 'package')
    let own: path = ($input | path join 'tar' 'pinpen')
    ^install -D -m 0644 ($SRC | path join 'pkg' 'optzst' 'PINPEN.md') ($own | path join 'PINPEN.md')
    for file in ['LICENSE-AGPL-3.txt' 'DEED-AGPL-3.txt' 'COPYRIGHT.txt'] {
        ^install -D -m 0644 ($SRC | path join $file) ($own | path join 'doc' 'legal' $file)
    }
    let tar_root: path = ($input | path join 'tar' 'qemu')
    let tree: path = ($tar_root | path join 'qemu')
    mkdir $tree
    ^cp -a $'($installed)/.' $'($tree)/'
    # A firmware or vhost-user descriptor names absolute host paths by its
    # format, which an install that moves can't keep; their images and
    # programs are taken by path.
    rm --recursive --force ($tree | path join 'share' 'qemu' 'firmware') ($tree | path join 'share' 'qemu' 'vhost-user')
    let legal: path = ($tree | path join 'share' 'doc' 'qemu')
    ^install -D -m 0644 ($qemu | path join 'COPYING') ($legal | path join 'COPYING')
    ^install -D -m 0644 ($qemu | path join 'LICENSE') ($legal | path join 'LICENSE')
    # The firmware's licenses, which QEMU's LICENSE leaves to its pc-bios/README.
    for file in ['README' 'edk2-licenses.txt'] {
        ^install -D -m 0644 ($qemu | path join 'pc-bios' $file) ($legal | path join 'pc-bios' $file)
    }
    $"($notice.line)\n" | save --raw --force ($legal | path join 'COPYRIGHT.txt')
    # optzst takes files at 0755 or 0644, directories, and links at or below
    # their own directories.
    ^find $tar_root -type d -exec chmod 0755 '{}' '+'
    ^find $tar_root -type f -perm /111 -exec chmod 0755 '{}' '+'
    ^find $tar_root -type f '!' -perm /111 -exec chmod 0644 '{}' '+'
    for link in (^find $tree -type l | lines) {
        let target: string = (^readlink $link | str trim)
        if ($target starts-with '/') or ($target | str contains '..') {
            error make {msg: $'the install holds a link optzst refuses: (relative $link $tree) -> ($target)'}
        }
    }
    let package_toml: string = (
        $"name = \"pinpen\"\nversion = \"($semver)\"\n"
        + (open --raw ($SRC | path join 'pkg' 'optzst' 'package.toml'))
        + "\n[[tar]]\nfilename = \"pinpen.tar\"\n\n[[tar]]\nfilename = \"qemu.tar\"\n"
    )
    $package_toml | save --raw --force ($input | path join 'package' 'package.toml')
    let qemu_toml: string = (
        (open --raw ($SRC | path join 'pkg' 'optzst' 'qemu.package.toml'))
        + $"\n[copyright]\nyear = ($notice.year)\nowner = \"($notice.owner)\"\n"
        + "source = \"qemu.tar:qemu/share/doc/qemu/COPYRIGHT.txt\"\n"
    )
    $qemu_toml | save --raw --force ($input | path join 'package' 'qemu.package.toml')
    $"platform = \"linux\"\narch = \"($arch)\"\n" | save --raw --force ($input | path join 'package' 'target.toml')
    {name: 'pinpen', semver: $semver, os: 'linux', arch: $arch}
    | to nuon
    | save --raw --force ($OUT | path join 'build.nuon')
}

# Each system emulator, tool, and helper answers its version, OpenSBI boots
# under TCG from the tree's own firmware, and the user-mode emulators, static
# and dynamic, run the base's own /bin/true; the failures are the answer.
def runs-bare [tree: path]: nothing -> list<string> {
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
def runs-system [tree: path]: nothing -> list<string> {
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
