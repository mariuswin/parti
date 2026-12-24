#!/bin/sh
set -eu
if mountpoint -q /mnt; then umount --recursive /mnt; fi
vgchange --activate n data
if test -e /dev/mapper/cryptroot; then cryptsetup close cryptroot; fi
