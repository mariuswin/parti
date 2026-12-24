#!/bin/sh
set -eu

parti_destroy() {
  # All disks at once: a file system on one disk can be mounted below a
  # mount point on another.  Reversing lsblk's tree output and keeping the
  # first occurrence of each name puts every device before its parents,
  # also for devices with several parents (RAID, LVM across disks).
  devices=$(lsblk --noheadings --raw --paths --output NAME "$@")
  children_first=$(printf '%s\n' "$devices" | sed -n '1!G;h;$p' | awk '!seen[$0]++')
  mounts=$(for dev in $children_first; do
             findmnt --noheadings --list --output TARGET --source "$dev" || true
           done | sort -r -u)
  if printf '%s\n' "$mounts" | grep -qxF /; then
    echo "parti: refusing to destroy $*: they hold the running root file system" >&2
    return 1
  fi
  printf '%s\n' "$mounts" | while IFS= read -r target; do
    if [ -n "$target" ]; then umount "$target"; fi
  done
  swaps=$(swapon --noheadings --raw --show=NAME || true)
  if [ -n "$swaps" ]; then
    for dev in $children_first; do
      real=$(readlink -f "$dev" 2>/dev/null || echo "$dev")
      if printf '%s\n' "$swaps" | grep -qxF -e "$dev" -e "$real"; then
        swapoff "$dev"
      fi
    done
  fi
  for dev in $children_first; do
    type=$(lsblk --noheadings --nodeps --raw --output TYPE "$dev" 2>/dev/null) || continue
    case $type in
      crypt) cryptsetup close "${dev#/dev/mapper/}" ;;
      lvm|dm) dmsetup remove "$dev" ;;
      raid*) mdadm --stop "$dev" ;;
      part|disk|loop) wipefs --all --force "$dev" ;;
    esac
  done
  for disk; do partprobe "$disk"; done
  udevadm settle
}

# tear down everything currently on the disks
parti_destroy /dev/disk/by-id/nvme-EXAMPLE_SYSTEM /dev/sdb
