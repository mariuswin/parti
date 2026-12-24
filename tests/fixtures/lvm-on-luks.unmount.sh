#!/bin/sh
set -eu
if findmnt --noheadings --output TARGET --types overlay --mountpoint /gnu/store; then echo 'parti: cow-store is active: the store and /tmp of the live system live on the target until reboot, so it cannot be unmounted now; reboot instead' >&2; exit 1; fi
swapoff /dev/mapper/vg0-swap || true
if mountpoint -q /mnt; then umount --recursive /mnt; fi
if test -e /dev/mapper/vg0-swap; then vgchange --activate n vg0; fi
if test -e /dev/mapper/cryptsystem; then cryptsetup close cryptsystem; fi
