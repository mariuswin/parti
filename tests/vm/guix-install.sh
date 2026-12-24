#!/bin/sh
# End-to-end install test (see tests/vm/guix-install.py).
#
#   tests/vm/guix-install.sh [SCENARIO...]
#
# Downloads the Guix 1.5.0 installation image into $PARTI_VM_CACHE
# (default ~/.cache/parti-vm) if it is not there, then installs and boots
# each scenario.  Needs Nix, KVM and network access; takes 15-40 minutes per
# scenario, mostly substitute downloads.
# SPDX-License-Identifier: MIT
set -eu

top=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
cache=${PARTI_VM_CACHE:-$HOME/.cache/parti-vm}
iso_name=guix-system-install-1.5.0.x86_64-linux.iso
iso=$cache/$iso_name
mkdir -p "$cache"

if [ ! -f "$iso" ]; then
  nix shell nixpkgs#aria2 -c aria2c -x 8 -s 8 -d "$cache" -o "$iso_name.part" \
    "https://ftpmirror.gnu.org/gnu/guix/$iso_name" \
    "https://ftp.gnu.org/gnu/guix/$iso_name"
  mv "$cache/$iso_name.part" "$iso"
fi

ovmf=$(nix build --no-link --print-out-paths nixpkgs#OVMF.fd)
exec nix shell nixpkgs#python3 nixpkgs#qemu_kvm nixpkgs#xorriso nixpkgs#git -c \
  python3 "$top/tests/vm/guix-install.py" \
    --iso "$iso" \
    --ovmf-code "$ovmf/FV/OVMF_CODE.fd" \
    --ovmf-vars "$ovmf/FV/OVMF_VARS.fd" \
    --workdir "$cache/runs" \
    "$@"
