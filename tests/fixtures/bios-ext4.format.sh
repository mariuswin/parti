#!/bin/sh
set -eu

# disk vda: /dev/vda (msdos)
wipefs --all --force /dev/vda
parted --script --align optimal /dev/vda -- mklabel msdos
parted --script --align optimal /dev/vda -- mkpart primary linux-swap 1MiB 2049MiB
parted --script --align optimal /dev/vda -- mkpart primary ext4 2049MiB 100%
partprobe /dev/vda
udevadm settle
mkswap -f -L swap /dev/vda1
mkfs.ext4 -F -O large_dir -L root /dev/vda2
