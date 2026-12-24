#!/bin/sh
set -eu

# open encrypted volumes and volume groups
test -e /dev/mapper/cryptsystem || cryptsetup open --type luks /dev/sda2 cryptsystem
vgchange --activate ay vg0

# mount file systems under /mnt
mkdir -p /mnt
mountpoint -q /mnt || mount -t ext4 /dev/mapper/vg0-root /mnt
mkdir -p /mnt/home
mountpoint -q /mnt/home || mount -t ext4 /dev/mapper/vg0-home /mnt/home
mkdir -p /mnt/boot/efi
mountpoint -q /mnt/boot/efi || mount -t vfat /dev/sda1 /mnt/boot/efi

# enable swap
swapon /dev/mapper/vg0-swap || true
