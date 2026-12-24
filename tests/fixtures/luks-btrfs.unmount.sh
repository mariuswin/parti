#!/bin/sh
set -eu
if herd status cow-store; then herd stop cow-store; fi
swapoff /dev/nvme0n1p2 || true
if mountpoint -q /mnt; then umount --recursive /mnt; fi
if test -e /dev/mapper/cryptroot; then cryptsetup close cryptroot; fi
