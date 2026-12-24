#!/bin/sh
set -eu
swapoff /dev/nvme0n1p2 || true
if mountpoint -q /mnt; then umount --recursive /mnt; fi
if test -e /dev/mapper/cryptroot; then cryptsetup close cryptroot; fi
