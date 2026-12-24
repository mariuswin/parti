#!/bin/sh
set -eu

# open encrypted volumes and volume groups
test -e /dev/mapper/cryptroot || cryptsetup open --type luks /dev/nvme0n1p3 cryptroot

# mount file systems under /mnt
mkdir -p /mnt
mountpoint -q /mnt || mount -t btrfs -o subvol=@root,compress=zstd /dev/mapper/cryptroot /mnt
mkdir -p /mnt/home
mountpoint -q /mnt/home || mount -t btrfs -o subvol=@home,compress=zstd,noatime /dev/mapper/cryptroot /mnt/home
mkdir -p /mnt/boot/efi
mountpoint -q /mnt/boot/efi || mount -t vfat /dev/nvme0n1p1 /mnt/boot/efi

# enable swap
swapon /dev/nvme0n1p2 || true
