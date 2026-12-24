#!/bin/sh
set -eu

guix_disko_destroy() {
  disk=$1
  devices=$(lsblk --noheadings --raw --paths --output NAME "$disk" | awk '!seen[$0]++')
  children_first=$(printf '%s\n' "$devices" | sed -n '1!G;h;$p')
  mounts=$(for dev in $devices; do
             findmnt --noheadings --list --output TARGET --source "$dev" || true
           done | sort -r -u)
  if printf '%s\n' "$mounts" | grep -qxF /; then
    echo "guix-disko: refusing to destroy $disk: it holds the running root file system" >&2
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
  partprobe "$disk"
  udevadm settle
}

# tear down everything currently on the disks
guix_disko_destroy /dev/disk/by-id/nvme-EXAMPLE_SYSTEM
guix_disko_destroy /dev/sdb
