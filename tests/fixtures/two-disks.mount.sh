#!/bin/sh
set -eu

# open encrypted volumes and volume groups
test -e /dev/mapper/cryptroot || cryptsetup open --type luks --key-file /tmp/root.key /dev/disk/by-id/nvme-EXAMPLE_SYSTEM-part2 cryptroot
vgchange --activate ay data

# mount file systems under /mnt
mkdir -p /mnt
mountpoint -q /mnt || mount -t ext4 /dev/mapper/cryptroot /mnt
mkdir -p /mnt/srv
mountpoint -q /mnt/srv || mount -t xfs /dev/mapper/data-srv /mnt/srv
mkdir -p /mnt/boot/efi
mountpoint -q /mnt/boot/efi || mount -t vfat /dev/disk/by-id/nvme-EXAMPLE_SYSTEM-part1 /mnt/boot/efi
mkdir -p /mnt/var/backup
mountpoint -q /mnt/var/backup || mount -t btrfs /dev/mapper/data-backup /mnt/var/backup
