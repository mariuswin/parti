#!/bin/sh
set -eu
if herd status cow-store; then herd stop cow-store; fi
swapoff /dev/vda1 || true
if mountpoint -q /mnt; then umount --recursive /mnt; fi
