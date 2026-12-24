#!/bin/sh
set -eu
if herd status cow-store; then herd stop cow-store; fi
if mountpoint -q /mnt; then umount --recursive /mnt; fi
if test -e /dev/mapper/data-srv; then vgchange --activate n data; fi
if test -e /dev/mapper/cryptroot; then cryptsetup close cryptroot; fi
