# parti

> **Warning: parti is experimental software.** It partitions, wipes
> and encrypts disks. A mistake in a disk file, or a bug in parti,
> destroys data without asking twice. Only use it on machines whose disks
> you can afford to lose, keep backups, and read the output of
> `parti render` before running anything with `--yes`. There is no
> warranty (see [LICENSE](LICENSE)).

Parti is [disco](https://github.com/nix-community/disko) for Guix! Declarative disk partitioning for GNU Guix System.
[Schemium](https://schemium.dev), the Guile desktop from mariuswin, uses it in its installer.

Disks of a machine are described in a Scheme file: partition table,
partitions, LUKS, LVM, file systems, btrfs subvolumes, swap, the EFI system
partition. From that one description `parti` will

- print the shell steps that partition and format the disks (`render`),
- tear down whatever is on the disks now: mounts, swap, LUKS, LVM, RAID
  (`destroy`),
- run the steps on a real machine (`format`, `mount`, `unmount`),
- print the `bootloader`, `mapped-devices`, `file-systems` and
  `swap-devices` fields that go into your `operating-system`
  (`os-config`), or hand them to `config.scm` as records
  (`(parti guix)`),
- or do all of it and run `guix system init` (`install`).

`guix system init` and `guix system reconfigure` never partition a disk, and
the graphical installer cannot be driven from a file. parti fills that
gap: you can install Guix System onto an empty disk with nothing typed by hand
except the LUKS passphrase.

## Status

Experimental, version 0.1.0. Besides unit and golden-file tests, parti is
tested in virtual machines (see [Testing](#testing)): destroy, format,
mount and unmount on virtual disks for six layouts, and complete installs
from the official Guix 1.5.0 installation image that are then booted, for
UEFI with LUKS and btrfs subvolumes, UEFI with LVM on LUKS, BIOS with
msdos and BIOS with GPT. It has not been used on real hardware yet. Read the
output of `parti render` before you run `format`.

## Difference to Guix's image tooling

Guix has declarative partitioning, but for building image files:
the `image` and `partition` records used by `guix system image` (see
[image Reference](https://guix.gnu.org/manual/devel/en/guix.html#image-Reference)
and
[partition Reference](https://guix.gnu.org/manual/devel/en/guix.html#partition-Reference))
produce a disk image, ISO or qcow2 file at build time. They do not
partition an existing disk, and they do not set up LUKS or LVM.

The installer (`gnu/installer/parted.scm`) partitions and formats real disks,
but only from its interactive UI: its records and formatting code depend on
guile-parted and the installer's own state and cannot be used from outside
it. parti runs the same `mkfs` invocations as the installer (for
example `mkfs.ext4 -O large_dir`) and writes the same kind of
`mapped-device`/`file-system` forms the installer puts into `config.scm`.

## Quick start

On the Guix System installation image, as root, with network access:

```sh
guix shell git -- git clone https://github.com/mariuswin/parti
cd parti
guix shell guile parted cryptsetup lvm2 btrfs-progs dosfstools e2fsprogs \
  xfsprogs util-linux mdadm
```

Write `disk.scm`:

```scheme
;; UEFI machine: EFI system partition, encrypted btrfs root with
;; subvolumes, separate swap partition.
(disk
 (name "main")
 (device "/dev/nvme0n1")
 (type 'gpt)
 (partitions
  (list (partition
         (label "ESP")
         (size "512M")
         (type 'efi)
         (mount-point "/boot/efi"))
        (partition
         (label "swap")
         (size "8G")
         (type 'linux-swap))
        (partition
         (label "root")
         (size 'rest)
         (type 'luks)
         (luks-name "cryptroot")
         (content
          (filesystem
           (type 'btrfs)
           (label "root")
           (mount-options '("compress=zstd"))
           (subvolumes
            (list (subvolume (name "@root") (mount-point "/"))
                  (subvolume (name "@home") (mount-point "/home")
                             (mount-options '("noatime")))))))))))
```

This describes the following layout:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/layout-dark.svg">
  <img src="docs/img/layout-light.svg" width="640" alt="Layers of the disk /dev/nvme0n1 with a GPT partition table. The 512M partition ESP holds a vfat file system mounted at /boot/efi. The 8G partition swap holds swap space. The partition root takes the rest and holds the LUKS volume cryptroot; inside it, a btrfs file system has the subvolumes @root, mounted at /, and @home, mounted at /home.">
</picture>

Then:

```sh
./bin/parti render --mode destroy,format disk.scm   # read this first
./bin/parti destroy --yes disk.scm     # tear down what is on the disks
./bin/parti format --yes disk.scm      # partition, format
./bin/parti mount disk.scm             # unlock, mount under /mnt, swapon
./bin/parti os-config disk.scm         # fields for config.scm
```

Write `/mnt/etc/config.scm` with those fields (see below), then install the
way the Guix manual describes. Keep `config.scm` out of `/tmp`: cow-store
bind-mounts `/mnt/tmp` over `/tmp`.

```sh
herd start cow-store /mnt
guix system init /mnt/etc/config.scm /mnt
```

`destroy` and `format` can be combined as `format --destroy --yes`, or
any modes as `run --mode destroy,format,mount --yes`, the way disko's
`--mode` works.

Or let parti run the whole sequence, destroy, format and mount
included:

```sh
./bin/parti install --yes disk.scm config.scm
```

`install` copies the configuration and the disk file to `ROOT/etc/` (so
`guix system reconfigure` finds them later; the configuration may load the
disk file from next to itself, see below), runs `herd start cow-store ROOT`
when the cow-store service exists (it does on the installation image), and
then `guix system init ROOT/etc/config.scm ROOT`.

After an install on the installation image, reboot. cow-store keeps the
live system's store and `/tmp` on the target until then, so `parti
unmount` refuses with a message instead of failing halfway.

More layouts are in [`examples/`](examples/): LVM on LUKS, legacy BIOS
with msdos, and two disks with an LVM data disk.

## Using the generated configuration

`parti os-config disk.scm` for the example above prints:

```scheme
(bootloader
 (bootloader-configuration
  (bootloader grub-efi-bootloader)
  (targets (list "/boot/efi"))))

(mapped-devices
 (list (mapped-device
        (source (uuid "7d2425a0-df11-4ca1-9bed-6a76ee538b80"))
        (target "cryptroot")
        (type luks-device-mapping))))

(file-systems
 (cons* (file-system
         (mount-point "/")
         (device "/dev/mapper/cryptroot")
         (type "btrfs")
         (options "subvol=@root,compress=zstd")
         (dependencies mapped-devices))
        (file-system
         (mount-point "/home")
         (device "/dev/mapper/cryptroot")
         (type "btrfs")
         (flags '(no-atime))
         (options "subvol=@home,compress=zstd")
         (dependencies mapped-devices))
        (file-system
         (mount-point "/boot/efi")
         (device (file-system-label "ESP"))
         (type "vfat"))
        %base-file-systems))

(swap-devices (list (swap-space (target (file-system-label "swap")))))
```

There are two ways to use it.

**Paste the fields** into your `operating-system`, in the printed order
(`file-systems` and `swap-devices` refer to `mapped-devices`). The result
needs only `(use-modules (gnu))` and does not depend on parti after
installation. Add fields such as `keyboard-layout` to the
`bootloader-configuration` as needed.

**Load the disk file from `config.scm`**, so the disk description stays the
only source of truth:

```scheme
(use-modules (gnu) (parti guix))

(define disks
  (load-disks (string-append (dirname (current-filename)) "/disk.scm")))

(operating-system
  ;; host-name, timezone, users, services ...
  (bootloader (disks-bootloader disks))
  (mapped-devices (disks-mapped-devices disks))
  (file-systems (append (disks-file-systems disks) %base-file-systems))
  (swap-devices (disks-swap-devices disks)))
```

This needs parti's `modules` directory on the load path whenever the
system is built: `guix system init -L /path/to/parti/modules config.scm
/mnt`, later `guix system reconfigure -L /path/to/parti/modules
/etc/config.scm`. (Point `-L` at `modules`, not at the checkout: when a
configuration fails to load, Guix loads every `.scm` file on the load path
while looking for hints, tests and examples included.)
`parti install -L DIR` passes `-L DIR` on to `guix system init`.

Or use parti as a channel (the repository has a `.guix-channel` file), so
`(parti guix)` is found without `-L`, for example in a `channels.scm` for
`guix time-machine` or `guix pull`:

```scheme
(cons (channel
       (name 'parti)
       (url "https://github.com/mariuswin/parti")
       (branch "main"))
      %default-channels)
```

The channel has no introduction yet, so Guix warns that it cannot
authenticate it.
[`examples/system/config.scm`](examples/system/config.scm) is a complete
example.

## How devices are referred to

- File systems and swap on plain partitions are referred to by **label**
  (`(file-system-label "root")`). The label is the partition's `label`
  unless `fs-label` says otherwise, so these file systems need one. The EFI
  system partition defaults to the label `ESP` and the mount point
  `/boot/efi`.
- File systems inside LUKS or LVM are referred to by their `/dev/mapper`
  name, with `(dependencies mapped-devices)`.
- LUKS volumes are referred to by **UUID**. parti passes
  `--uuid` to `cryptsetup luksFormat` and writes the same UUID into the
  configuration, so `os-config` works without reading the disk. The UUID is
  derived from the disk device and the LUKS name; set `luks-uuid` to choose
  one yourself.
- LUKS volumes are created with `--type luks2 --pbkdf pbkdf2` by default.
  On Guix System the kernel is in `/gnu/store` on the root file system, so
  GRUB itself has to unlock an encrypted root, and GRUB cannot open LUKS2
  volumes that use argon2. Override with `luks-format-options`.
- Mount options are written the way mount(8) takes them. Guix mounts with
  mount(2), so in the generated configuration generic options go into
  `flags` (`noatime` becomes `no-atime`; likewise `ro`, `nosuid`, `nodev`,
  `noexec`, `nodiratime`, `strictatime`, `lazytime`), `nofail` becomes
  `(mount-may-fail? #t)`, `noauto` becomes `(mount? #f)`, `rw` and
  `relatime` are dropped, and only the rest ends up in `options`. Generic
  options Guix cannot express (`sync`, `user`, ...) are rejected.
- Without a `passphrase-file`, cryptsetup asks for the passphrase on the
  terminal (twice when formatting, once when opening). With one, the file's
  whole content is the passphrase, so write it without a trailing newline:
  `printf '%s' 'passphrase' > /tmp/root.key`. At boot you type the same
  passphrase. The key file is not copied into the installed system.

## Disk description reference

A disk file is evaluated by Guile with the DSL in scope. Its last expression
must be a `(disk ...)` or a list of them. Unknown fields are errors.

`(disk ...)`

| field        | default            | meaning                                         |
|--------------|--------------------|-------------------------------------------------|
| `device`     | required           | `/dev/sda`, `/dev/nvme0n1`, `/dev/disk/by-id/…` |
| `name`       | device basename    | used in GPT partition names and messages        |
| `type`       | `'gpt`             | `'gpt` or `'msdos` (at most 4 partitions)       |
| `partitions` | `'()`              | list of `(partition ...)`, in disk order        |

`(partition ...)`

| field                 | default                 | meaning |
|-----------------------|-------------------------|---------|
| `size`                | required                | `"512M"`, `"20G"`, `"1T"` (binary units), or `'rest` for the last partition |
| `type`                | required                | `'efi`, `'vfat`, `'ext4`, `'btrfs`, `'xfs`, `'linux-swap`, `'luks`, `'lvm`, `'bios-boot` |
| `label`               | `#f`                    | GPT partition name and default file system label |
| `fs-label`            | `label`                 | file system label, if different |
| `mount-point`         | `#f`                    | absolute file name |
| `mount-options`       | `'()`                   | list of strings |
| `subvolumes`          | `'()`                   | btrfs only: list of `(subvolume ...)` |
| `format-options`      | `'()`                   | extra arguments for `mkfs` |
| `encrypted`           | `#f`                    | `#t` wraps this partition's file system (or LVM) in LUKS |
| `luks-name`           | `"crypt" + label`       | name under `/dev/mapper` |
| `luks-uuid`           | derived                 | UUID for `luksFormat` |
| `luks-format-options` | `--type luks2 --pbkdf pbkdf2` | options for `luksFormat` |
| `passphrase-file`     | `#f`                    | key file used while formatting and mounting |
| `content`             | `#f`                    | for `'luks`: a `(filesystem ...)` or `(lvm-group ...)`; for `'lvm`: an `(lvm-group ...)` |

`'luks` with a `content` and `(encrypted #t)` on a plain type describe the
same thing; the second is shorter when the LUKS volume holds one file
system. `'bios-boot` is the 1 MiB partition GRUB needs on GPT disks booted
in BIOS mode.

`(filesystem ...)`: `type` (required), `label`, `mount-point`,
`mount-options`, `subvolumes`, `format-options`.

`(lvm-group ...)`: `name` (required), `volumes`: a list of
`(logical-volume ...)` with `name`, `size` (required; `'rest` for the last
volume), `type` (required), `label`, `mount-point`, `mount-options`,
`subvolumes`, `format-options`.

`(subvolume ...)`: `name` (required, for example `"@home"`; nested names
like `"@/var"` must come after their parent), `mount-point`,
`mount-options`. The file system's `mount-options` apply to all its
subvolumes, followed by the subvolume's own.

## Commands

```
parti render    [--mode=MODES] [--root=DIR]                DISK-FILE
parti destroy   --yes | --dry-run                          DISK-FILE
parti format    --yes | --dry-run [--destroy]              DISK-FILE
parti run       --mode=MODES [--yes] [--dry-run] [--root=DIR] DISK-FILE
parti mount     [--root=DIR] [--dry-run]                   DISK-FILE
parti unmount   [--root=DIR] [--dry-run]                   DISK-FILE
parti os-config                                            DISK-FILE
parti install   --yes | --dry-run [--root=DIR] [-L DIR]    DISK-FILE CONFIG-FILE
```

- `render` prints a POSIX shell script and runs nothing. `--mode` takes a
  comma-separated list of `destroy`, `format`, `mount`, `unmount`, run in
  the given order, as in disko; the default is `format`. `run` executes the
  same list.
- `destroy`, `format`, `install`, and `run` with a mode that includes
  `destroy` or `format`, delete all data on every disk in the file. Without
  `--yes` they list those disks and stop with exit status 2. `--dry-run`
  prints the steps instead of running them. Before running anything, they
  check that every disk is a block device.
- `destroy` looks at the current state of each disk, not at the disk file.
  Using `lsblk`, it finds the disk, its partitions and everything stacked on
  them (LUKS mappings, logical volumes, md arrays). Then it unmounts every
  file system on them, deepest mount point first, disables swap on them, and,
  innermost layer first, closes LUKS mappings, removes device-mapper (LVM)
  devices, stops md arrays and runs `wipefs --all` on every partition and
  on the disk. It refuses a disk that holds the running root file system.
  A volume group that also has physical volumes on disks not in the file
  is left broken. `install` always runs `destroy` first.
- `format` runs `wipefs` on the disk, `parted`, `cryptsetup luksFormat`/`open`,
  `pvcreate`/`vgcreate`/`lvcreate`, `mkfs.*`/`mkswap` and creates btrfs
  subvolumes. LUKS volumes stay open and volume groups active afterwards.
- `mount` opens LUKS volumes that are not open yet, activates volume
  groups, mounts everything under `--root` (default `/mnt`), parents first,
  skipping mount points that are already mounted, and enables swap.
- `unmount` disables swap, unmounts `--root` recursively, deactivates volume
  groups and closes LUKS volumes. Running `mount` or `unmount` twice is
  harmless. It refuses while cow-store is active (see above).

The commands need, from Guix: `parted` (includes `partprobe`),
`util-linux`, `cryptsetup`, `lvm2` (includes `dmsetup`), `mdadm` (only to
destroy old RAID arrays), `e2fsprogs`, `btrfs-progs`,
`dosfstools`, `xfsprogs`, plus `eudev` for `udevadm` (present on the
installation image). The program itself needs only Guile 3.

## Testing

No disks, root or Guix daemon needed. The runner that executes commands is
a parameter, so the tests replace it with one that records the commands and
answers with chosen exit statuses.

```sh
make check        # unit tests, golden files, destroy behaviour, shellcheck
make check-guix   # evaluate generated config with real Guix records
```

- `tests/unit.scm` (SRFI 64): DSL records, validation errors, sizes,
  partition names, UUIDs, shell quoting, plan order, the executor with a
  mock runner, and the command line, including the refusal without `--yes`.
- `tests/fixtures.scm`: renders format, mount and unmount plans and the
  os-config output for every file in `examples/` and compares them with
  `tests/fixtures/`. After a deliberate change, run `make update-fixtures`
  and review the diff.
- `tests/destroy.sh`: runs the rendered destroy script against stub
  versions of `lsblk`, `findmnt`, `swapon`, `umount`, `cryptsetup`,
  `dmsetup`, `mdadm` and `wipefs` that simulate a disk (LUKS with btrfs
  mounts, LVM on LUKS with swap, an old RAID member, a disk holding `/`, an
  empty disk) and checks the commands and their order.
- `tests/guix.scm`: needs the `guix` command but not the daemon. It
  evaluates each os-config fixture inside an `operating-system` and checks
  the resulting file systems, mapped devices, dependencies, swap and
  bootloader, and does the same through `(parti guix)` and
  `examples/system/config.scm`.

On Guix: `guix shell guile shellcheck make -- make check`. On Nix:
`nix develop -c make check`, `nix develop .#guix -c make check-guix`, or
`nix flake check` (which includes the disk VM tests below).

### Virtual machine tests

Two sets, both needing KVM:

- **Disk operations** (`tests/vm/nixos.nix`, NixOS test framework, offline,
  run by `nix flake check` or one at a time with
  `nix build .#checks.x86_64-linux.vm-luks-btrfs -L`). Each scenario gets a
  VM with blank virtual disks and runs, against `tests/vm/disks/*.scm`:
  refusal without `--yes`, dry run, format, mount, mount again, data
  surviving unmount and mount, unmount twice, destroy of a mounted stack,
  destroy of a clean disk, and `run --mode destroy,format,mount` over a live
  stack. Results are checked with `findmnt`, `swapon`, `blkid`, `sfdisk`,
  `cryptsetup luksDump`, `lvs`/`pvs` and `btrfs subvolume list` against
  expectations written into the test. Scenarios: `vm-luks-btrfs`,
  `vm-lvm-on-luks`, `vm-bios-ext4`, `vm-gpt-bios`, `vm-two-disks`, and
  `vm-destroy` (leftover md RAID1 and LVM spanning two disks, the disk
  holding the running root, `format --destroy` over an open stack).
- **Install and boot** (`tests/vm/guix-install.sh [SCENARIO...]`, needs
  network for substitutes, about 5 minutes per scenario after the 1.2 GB
  image download). It boots the official Guix 1.5.0 installation image in
  QEMU, gets a root shell on the serial port by typing on the installer's
  tty3, mounts a CD carrying this checkout, and follows the Quick start:
  `guix shell ... -- parti install --yes ...`. Then it boots the installed
  disk on its own, answers the LUKS passphrase prompts of GRUB and the
  initrd, logs in as root and checks mounts, subvolumes, swap and
  `/etc/config.scm`. Scenarios in `tests/vm/guix/`: `efi-luks-btrfs`
  and `efi-lvm-on-luks` (configuration through `(parti guix)`),
  `bios-msdos` (configuration pasted from `parti os-config`) and
  `bios-gpt`. Serial transcripts are kept in `~/.cache/parti-vm/runs/`.

## Not done yet

- Use on real hardware; NVMe device names and `/dev/disk/by-id` paths are
  only covered by unit tests.
- ZFS, mdraid, tmpfs, msdos extended partitions, volume groups spanning
  several disks, LUKS inside a logical volume, percentage sizes.
- Hibernation (`resume=`), key files in the initrd, TPM unlocking.
- A Guix package and channel, so the tool can be installed with `guix
  install` and the module used without `-L`.

## License

MIT, see [LICENSE](LICENSE).
