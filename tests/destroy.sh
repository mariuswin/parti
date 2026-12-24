#!/bin/sh
# Behaviour test for the destroy step: run the script that
# 'parti render --mode destroy' prints against stub versions of lsblk,
# findmnt, swapon, umount, cryptsetup, ... that simulate a disk and log what
# they are asked to do.  No real devices are touched.
#
# Usage: sh tests/destroy.sh   (from the repository root; needs guile)
# SPDX-License-Identifier: MIT
set -eu

top=$(pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

# Write the stubs.  State lives in $STATE: 'tree' holds "NAME TYPE" lines in
# lsblk order, 'mounts' holds "SOURCE TARGET" lines, 'swaps' device names.
mkdir "$work/bin"
stub() { cat > "$work/bin/$1"; chmod +x "$work/bin/$1"; }

stub lsblk <<'EOF'
#!/bin/sh
for dev; do :; done                      # last argument
case " $* " in
  *" --nodeps "*)
    awk -v d="$dev" '$1 == d { print $2; found = 1 } END { exit !found ? 32 : 0 }' "$STATE/tree" ;;
  *) awk '{ print $1 }' "$STATE/tree" ;;
esac
EOF

stub findmnt <<'EOF'
#!/bin/sh
for dev; do :; done
awk -v d="$dev" '$1 == d { print $2; found = 1 } END { exit !found }' "$STATE/mounts"
EOF

stub swapon <<'EOF'
#!/bin/sh
cat "$STATE/swaps"
EOF

stub log-and-remove <<'EOF'
#!/bin/sh
# log-and-remove FILE FIELD VALUE CMD ARGS...: log CMD, drop VALUE from FILE.
file=$1 field=$2 value=$3; shift 3
echo "$*" >> "$STATE/log"
awk -v f="$field" -v v="$value" '$f != v' "$STATE/$file" > "$STATE/tmp"
mv "$STATE/tmp" "$STATE/$file"
EOF

stub umount <<'EOF'
#!/bin/sh
exec log-and-remove mounts 2 "$1" umount "$@"
EOF
stub swapoff <<'EOF'
#!/bin/sh
exec log-and-remove swaps 1 "$1" swapoff "$@"
EOF
stub cryptsetup <<'EOF'
#!/bin/sh
exec log-and-remove tree 1 "/dev/mapper/$2" cryptsetup "$@"
EOF
stub dmsetup <<'EOF'
#!/bin/sh
exec log-and-remove tree 1 "$2" dmsetup "$@"
EOF
for cmd in mdadm wipefs partprobe udevadm; do
  stub $cmd <<EOF
#!/bin/sh
echo "$cmd \$*" >> "\$STATE/log"
EOF
done

# run NAME DISK-FILE EXPECTED-STATUS: render the destroy script, run it with
# the stubs, and compare the log with $work/expected.
run() {
  name=$1 file=$2 expected_status=$3
  "$top/bin/parti" render --mode destroy "$top/$file" > "$work/script.sh"
  : > "$STATE/log"
  status=0
  PATH="$work/bin:$PATH" sh "$work/script.sh" 2> "$work/stderr" || status=$?
  if [ "$status" -ne "$expected_status" ]; then
    echo "FAIL $name: exit status $status, expected $expected_status"
    cat "$work/stderr"
    failures=$((failures + 1))
  elif ! diff -u "$work/expected" "$STATE/log"; then
    echo "FAIL $name: unexpected commands (diff above)"
    failures=$((failures + 1))
  else
    echo "ok   $name"
  fi
}

export STATE="$work/state"
mkdir "$STATE"

# 1. LUKS + btrfs subvolumes mounted under /mnt, ESP on top, active swap.
cat > "$STATE/tree" <<'EOF'
/dev/nvme0n1 disk
/dev/nvme0n1p1 part
/dev/nvme0n1p2 part
/dev/nvme0n1p3 part
/dev/mapper/cryptroot crypt
EOF
cat > "$STATE/mounts" <<'EOF'
/dev/mapper/cryptroot /mnt
/dev/mapper/cryptroot /mnt/home
/dev/nvme0n1p1 /mnt/boot/efi
EOF
echo /dev/nvme0n1p2 > "$STATE/swaps"
cat > "$work/expected" <<'EOF'
umount /mnt/home
umount /mnt/boot/efi
umount /mnt
swapoff /dev/nvme0n1p2
cryptsetup close cryptroot
wipefs --all --force /dev/nvme0n1p3
wipefs --all --force /dev/nvme0n1p2
wipefs --all --force /dev/nvme0n1p1
wipefs --all --force /dev/nvme0n1
partprobe /dev/nvme0n1
udevadm settle
EOF
run "luks-btrfs: unmount deepest first, swapoff, close, wipe" examples/luks-btrfs.scm 0

# 2. LVM on LUKS with swap on a logical volume; lsblk lists the stack below
#    the crypt device.
cat > "$STATE/tree" <<'EOF'
/dev/sda disk
/dev/sda1 part
/dev/sda2 part
/dev/mapper/cryptsystem crypt
/dev/mapper/vg0-swap lvm
/dev/mapper/vg0-root lvm
/dev/mapper/vg0-home lvm
EOF
cat > "$STATE/mounts" <<'EOF'
/dev/mapper/vg0-root /mnt
/dev/mapper/vg0-home /mnt/home
EOF
echo /dev/mapper/vg0-swap > "$STATE/swaps"
cat > "$work/expected" <<'EOF'
umount /mnt/home
umount /mnt
swapoff /dev/mapper/vg0-swap
dmsetup remove /dev/mapper/vg0-home
dmsetup remove /dev/mapper/vg0-root
dmsetup remove /dev/mapper/vg0-swap
cryptsetup close cryptsystem
wipefs --all --force /dev/sda2
wipefs --all --force /dev/sda1
wipefs --all --force /dev/sda
partprobe /dev/sda
udevadm settle
EOF
run "lvm-on-luks: remove LVs before closing LUKS" examples/lvm-on-luks.scm 0

# 3. Old md RAID member, nothing mounted.
cat > "$STATE/tree" <<'EOF'
/dev/vda disk
/dev/vda1 part
/dev/md127 raid1
EOF
: > "$STATE/mounts"
: > "$STATE/swaps"
cat > "$work/expected" <<'EOF'
mdadm --stop /dev/md127
wipefs --all --force /dev/vda1
wipefs --all --force /dev/vda
partprobe /dev/vda
udevadm settle
EOF
run "raid: stop the array, then wipe" examples/bios-ext4.scm 0

# 4. The disk holds the running root: refuse and touch nothing.
cat > "$STATE/tree" <<'EOF'
/dev/vda disk
/dev/vda1 part
EOF
echo "/dev/vda1 /" > "$STATE/mounts"
: > "$STATE/swaps"
: > "$work/expected"
run "refuses the disk holding /" examples/bios-ext4.scm 1
grep -q "running root file system" "$work/stderr" \
  || { echo "FAIL refusal message missing"; failures=$((failures + 1)); }

# 5. Already clean disk: only wipes.
cat > "$STATE/tree" <<'EOF'
/dev/vda disk
EOF
: > "$STATE/mounts"
cat > "$work/expected" <<'EOF'
wipefs --all --force /dev/vda
partprobe /dev/vda
udevadm settle
EOF
run "empty disk" examples/bios-ext4.scm 0

# 6. Two disks, the second mounted below the first, and an md array spanning
#    both (lsblk lists it under each member).
cat > "$STATE/tree" <<'EOF'
/dev/disk/by-id/nvme-EXAMPLE_SYSTEM disk
/dev/disk/by-id/nvme-EXAMPLE_SYSTEM-part1 part
/dev/md0 raid1
/dev/disk/by-id/nvme-EXAMPLE_SYSTEM-part2 part
/dev/mapper/cryptroot crypt
/dev/sdb disk
/dev/sdb1 part
/dev/md0 raid1
/dev/mapper/data-srv lvm
EOF
cat > "$STATE/mounts" <<'EOF'
/dev/mapper/cryptroot /mnt
/dev/mapper/data-srv /mnt/srv
EOF
: > "$STATE/swaps"
cat > "$work/expected" <<'EOF'
umount /mnt/srv
umount /mnt
dmsetup remove /dev/mapper/data-srv
mdadm --stop /dev/md0
wipefs --all --force /dev/sdb1
wipefs --all --force /dev/sdb
cryptsetup close cryptroot
wipefs --all --force /dev/disk/by-id/nvme-EXAMPLE_SYSTEM-part2
wipefs --all --force /dev/disk/by-id/nvme-EXAMPLE_SYSTEM-part1
wipefs --all --force /dev/disk/by-id/nvme-EXAMPLE_SYSTEM
partprobe /dev/disk/by-id/nvme-EXAMPLE_SYSTEM
partprobe /dev/sdb
udevadm settle
EOF
run "two disks: unmount across disks, shared md array first" examples/two-disks.scm 0

echo "$failures destroy test failure(s)"
[ "$failures" -eq 0 ]
