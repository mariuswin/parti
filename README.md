# guix-disko

> **Warning: guix-disko is experimental software.** It partitions, wipes
> and encrypts disks. A mistake in a disk file, or a bug in guix-disko,
> destroys data without asking twice. Only use it on machines whose disks
> you can afford to lose, keep backups, and read the output of
> `guix-disko render` before running anything with `--yes`. There is no
> warranty (see [LICENSE](LICENSE)).

Declarative disk partitioning for GNU Guix System, in the spirit of
[disko](https://github.com/nix-community/disko) for NixOS.

You describe the disks of a machine in a Scheme file: partition table,
partitions, LUKS, LVM, file systems, btrfs subvolumes, swap, the EFI system
partition. From that one description `guix-disko` will

- print the shell steps that partition and format the disks (`render`),
- tear down whatever is on the disks now: mounts, swap, LUKS, LVM, RAID
  (`destroy`),
- run the steps on a real machine (`format`, `mount`, `unmount`),
- print the `bootloader`, `mapped-devices`, `file-systems` and
  `swap-devices` fields that go into your `operating-system`
  (`os-config`), or hand them to `config.scm` as records
  (`(guix-disko guix)`),
- or do all of it and run `guix system init` (`install`).

`guix system init` and `guix system reconfigure` never partition a disk, and
the graphical installer cannot be driven from a file. guix-disko fills that
gap: you can install Guix System onto an empty disk with nothing typed by hand
except the LUKS passphrase.

## Status

Experimental, version 0.1.0. The DSL, the plans, the generated configuration
and the command line are covered by tests that need no disks (see
[Testing](#testing)). The generated configuration is checked by evaluating
it with real Guix records. **It has not been run against a real disk or VM
yet.** Read the output of `guix-disko render` before you run `format`.

## Not the same as Guix's image tooling

Guix already has declarative partitioning, but for building image files:
the `image` and `partition` records used by `guix system image` (see
[image Reference](https://guix.gnu.org/manual/devel/en/guix.html#image-Reference)
and
[partition Reference](https://guix.gnu.org/manual/devel/en/guix.html#partition-Reference))
produce a disk image, ISO or qcow2 file at build time. They do not
partition an existing disk, and they do not set up LUKS or LVM.

The installer (`gnu/installer/parted.scm`) partitions and formats real disks,
but only from its interactive UI: its records and formatting code depend on
guile-parted and the installer's own state and cannot be used from outside
it. guix-disko runs the same `mkfs` invocations as the installer (for
example `mkfs.ext4 -O large_dir`) and writes the same kind of
`mapped-device`/`file-system` forms the installer puts into `config.scm`.

## Quick start

On the Guix System installation image, as root, with network access:

```sh
guix shell git -- git clone https://github.com/mariuswin/guix-disko
cd guix-disko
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

Then:

```sh
./bin/guix-disko render --mode destroy,format disk.scm   # read this first
./bin/guix-disko destroy --yes disk.scm     # tear down what is on the disks
./bin/guix-disko format --yes disk.scm      # partition, format
./bin/guix-disko mount disk.scm             # unlock, mount under /mnt, swapon
./bin/guix-disko os-config disk.scm         # fields for config.scm
```

Write `/mnt/etc/config.scm` with those fields (see below), then install the
way the Guix manual describes:

```sh
herd start cow-store /mnt
guix system init /mnt/etc/config.scm /mnt
```

`destroy` and `format` can be combined as `format --destroy --yes`, or
any modes as `run --mode destroy,format,mount --yes`, the way disko's
`--mode` works.

Or let guix-disko run the whole sequence, destroy, format and mount
included:

```sh
./bin/guix-disko install --yes disk.scm config.scm
```

`install` runs `herd start cow-store ROOT` when the cow-store service exists
(it does on the installation image). It does not copy `config.scm` into the
new system; put it into `/mnt/etc/` yourself so that
`guix system reconfigure` finds it later.

More layouts are in [`examples/`](examples/): LVM on LUKS, legacy BIOS
with msdos, and two disks with an LVM data disk.

## Using the generated configuration

`guix-disko os-config disk.scm` for the example above prints:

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
         (options "subvol=@home,compress=zstd,noatime")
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
needs only `(use-modules (gnu))` and does not depend on guix-disko after
installation. Add fields such as `keyboard-layout` to the
`bootloader-configuration` as needed.

**Load the disk file from `config.scm`**, so the disk description stays the
only source of truth:

```scheme
(use-modules (gnu) (guix-disko guix))

(define disks
  (load-disks (string-append (dirname (current-filename)) "/disk.scm")))

(operating-system
  ;; host-name, timezone, users, services ...
  (bootloader (disks-bootloader disks))
  (mapped-devices (disks-mapped-devices disks))
  (file-systems (append (disks-file-systems disks) %base-file-systems))
  (swap-devices (disks-swap-devices disks)))
```

This needs the guix-disko checkout on the load path whenever the system is
built: `guix system init -L /path/to/guix-disko config.scm /mnt`, later
`guix system reconfigure -L /path/to/guix-disko /etc/config.scm`.
`guix-disko install -L DIR` passes `-L DIR` on to `guix system init`.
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
- LUKS volumes are referred to by **UUID**. guix-disko passes
  `--uuid` to `cryptsetup luksFormat` and writes the same UUID into the
  configuration, so `os-config` works without reading the disk. The UUID is
  derived from the disk device and the LUKS name; set `luks-uuid` to choose
  one yourself.
- LUKS volumes are created with `--type luks2 --pbkdf pbkdf2` by default.
  On Guix System the kernel is in `/gnu/store` on the root file system, so
  GRUB itself has to unlock an encrypted root, and GRUB cannot open LUKS2
  volumes that use argon2. Override with `luks-format-options`.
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
guix-disko render    [--mode=MODES] [--root=DIR]                DISK-FILE
guix-disko destroy   --yes | --dry-run                          DISK-FILE
guix-disko format    --yes | --dry-run [--destroy]              DISK-FILE
guix-disko run       --mode=MODES [--yes] [--dry-run] [--root=DIR] DISK-FILE
guix-disko mount     [--root=DIR] [--dry-run]                   DISK-FILE
guix-disko unmount   [--root=DIR] [--dry-run]                   DISK-FILE
guix-disko os-config                                            DISK-FILE
guix-disko install   --yes | --dry-run [--root=DIR] [-L DIR]    DISK-FILE CONFIG-FILE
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
  groups and closes LUKS volumes.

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
  bootloader, and does the same through `(guix-disko guix)` and
  `examples/system/config.scm`.

On Guix: `guix shell guile shellcheck make -- make check`. On Nix:
`nix develop -c make check`, `nix develop .#guix -c make check-guix`, or
`nix flake check`.

## Not done yet

- A test that runs `destroy`, `format`, `mount` and `install` on loop
  devices or in a VM, and a boot test of the result. The destroy logic is
  only tested against stubs so far.
- ZFS, mdraid, tmpfs, msdos extended partitions, volume groups spanning
  several disks, LUKS inside a logical volume, percentage sizes.
- Hibernation (`resume=`), key files in the initrd, TPM unlocking.
- A Guix package and channel, so the tool can be installed with `guix
  install` and the module used without `-L`.

## License

MIT, see [LICENSE](LICENSE).
