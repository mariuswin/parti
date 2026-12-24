#!/bin/sh
set -eu

# disk main: /dev/nvme0n1 (gpt)
wipefs --all --force /dev/nvme0n1
parted --script --align optimal /dev/nvme0n1 -- mklabel gpt
parted --script --align optimal /dev/nvme0n1 -- mkpart ESP fat32 1MiB 513MiB
parted --script --align optimal /dev/nvme0n1 -- set 1 esp on
parted --script --align optimal /dev/nvme0n1 -- mkpart swap linux-swap 513MiB 8705MiB
parted --script --align optimal /dev/nvme0n1 -- mkpart root 8705MiB 100%
partprobe /dev/nvme0n1
udevadm settle
mkfs.fat -F 32 -n ESP /dev/nvme0n1p1
mkswap -f -L swap /dev/nvme0n1p2

# LUKS volume cryptroot on /dev/nvme0n1p3
cryptsetup --batch-mode luksFormat --type luks2 --pbkdf pbkdf2 --uuid 7d2425a0-df11-4ca1-9bed-6a76ee538b80 --verify-passphrase /dev/nvme0n1p3
cryptsetup open --type luks /dev/nvme0n1p3 cryptroot
mkfs.btrfs -f -L root /dev/mapper/cryptroot
mkdir -p /tmp/guix-disko-btrfs
mount -t btrfs /dev/mapper/cryptroot /tmp/guix-disko-btrfs
btrfs subvolume create /tmp/guix-disko-btrfs/@root
btrfs subvolume create /tmp/guix-disko-btrfs/@home
umount /tmp/guix-disko-btrfs
