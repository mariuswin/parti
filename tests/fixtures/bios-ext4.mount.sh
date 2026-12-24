#!/bin/sh
set -eu

# mount file systems under /mnt
mkdir -p /mnt
mountpoint -q /mnt || mount -t ext4 /dev/vda2 /mnt

# enable swap
swapon /dev/vda1 || true
