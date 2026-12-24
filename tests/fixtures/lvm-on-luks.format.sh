#!/bin/sh
set -eu

# disk main: /dev/sda (gpt)
wipefs --all --force /dev/sda
parted --script --align optimal /dev/sda -- mklabel gpt
parted --script --align optimal /dev/sda -- mkpart ESP fat32 1MiB 1025MiB
parted --script --align optimal /dev/sda -- set 1 esp on
parted --script --align optimal /dev/sda -- mkpart system 1025MiB 100%
partprobe /dev/sda
udevadm settle
mkfs.fat -F 32 -n ESP /dev/sda1

# LUKS volume cryptsystem on /dev/sda2
cryptsetup --batch-mode luksFormat --type luks2 --pbkdf pbkdf2 --uuid fb83267c-9699-496d-905f-774d202b092c --verify-passphrase /dev/sda2
cryptsetup open --type luks /dev/sda2 cryptsystem

# LVM volume group vg0 on /dev/mapper/cryptsystem
pvcreate --yes /dev/mapper/cryptsystem
vgcreate vg0 /dev/mapper/cryptsystem
lvcreate --yes --wipesignatures y --size 8G --name swap vg0
lvcreate --yes --wipesignatures y --size 60G --name root vg0
lvcreate --yes --wipesignatures y --extents 100%FREE --name home vg0
mkswap -f /dev/mapper/vg0-swap
mkfs.ext4 -F -O large_dir /dev/mapper/vg0-root
mkfs.ext4 -F -O large_dir /dev/mapper/vg0-home
