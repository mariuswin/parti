#!/bin/sh
set -eu

# disk system: /dev/disk/by-id/nvme-EXAMPLE_SYSTEM (gpt)
wipefs --all --force /dev/disk/by-id/nvme-EXAMPLE_SYSTEM
parted --script --align optimal /dev/disk/by-id/nvme-EXAMPLE_SYSTEM -- mklabel gpt
parted --script --align optimal /dev/disk/by-id/nvme-EXAMPLE_SYSTEM -- mkpart ESP fat32 1MiB 513MiB
parted --script --align optimal /dev/disk/by-id/nvme-EXAMPLE_SYSTEM -- set 1 esp on
parted --script --align optimal /dev/disk/by-id/nvme-EXAMPLE_SYSTEM -- mkpart root 513MiB 100%
partprobe /dev/disk/by-id/nvme-EXAMPLE_SYSTEM
udevadm settle
mkfs.fat -F 32 -n ESP /dev/disk/by-id/nvme-EXAMPLE_SYSTEM-part1

# LUKS volume cryptroot on /dev/disk/by-id/nvme-EXAMPLE_SYSTEM-part2
cryptsetup --batch-mode luksFormat --type luks2 --pbkdf pbkdf2 --uuid b4cf3466-fa9f-4f2d-b24b-33491d99b796 /dev/disk/by-id/nvme-EXAMPLE_SYSTEM-part2 /tmp/root.key
cryptsetup open --type luks --key-file /tmp/root.key /dev/disk/by-id/nvme-EXAMPLE_SYSTEM-part2 cryptroot
mkfs.ext4 -F -O large_dir -L root /dev/mapper/cryptroot

# disk data: /dev/sdb (gpt)
wipefs --all --force /dev/sdb
parted --script --align optimal /dev/sdb -- mklabel gpt
parted --script --align optimal /dev/sdb -- mkpart data 1MiB 100%
parted --script --align optimal /dev/sdb -- set 1 lvm on
partprobe /dev/sdb
udevadm settle

# LVM volume group data on /dev/sdb1
pvcreate --yes /dev/sdb1
vgcreate data /dev/sdb1
lvcreate --yes --wipesignatures y --size 100G --name srv data
lvcreate --yes --wipesignatures y --extents 100%FREE --name backup data
mkfs.xfs -f /dev/mapper/data-srv
mkfs.btrfs -f /dev/mapper/data-backup
