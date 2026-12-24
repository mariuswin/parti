#!/bin/sh
set -eu
if herd status cow-store; then herd stop cow-store; fi
swapoff /dev/mapper/vg0-swap || true
if mountpoint -q /mnt; then umount --recursive /mnt; fi
if test -e /dev/mapper/vg0-swap; then vgchange --activate n vg0; fi
if test -e /dev/mapper/cryptsystem; then cryptsetup close cryptsystem; fi
