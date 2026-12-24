#!/bin/sh
set -eu
swapoff /dev/mapper/vg0-swap || true
if mountpoint -q /mnt; then umount --recursive /mnt; fi
vgchange --activate n vg0
if test -e /dev/mapper/cryptsystem; then cryptsetup close cryptsystem; fi
