;; operating-system fields for the disk layout in examples/luks-btrfs.scm.
;; Put them into your (operating-system ...) in this order, and add
;; (use-modules (gnu)) at the top of the file.

(bootloader
 (bootloader-configuration
  (bootloader grub-efi-bootloader)
  (targets (list "/boot/efi"))))

(mapped-devices
 (list (mapped-device
        (source (uuid "7d2425a0-df11-4ca1-9bed-6a76ee538b80"))
        (target "cryptroot")
        (type luks-device-mapping))))

(file-systems
 (cons* (file-system
         (mount-point "/")
         (device "/dev/mapper/cryptroot")
         (type "btrfs")
         (options "subvol=@root,compress=zstd")
         (dependencies mapped-devices))
        (file-system
         (mount-point "/home")
         (device "/dev/mapper/cryptroot")
         (type "btrfs")
         (options "subvol=@home,compress=zstd,noatime")
         (dependencies mapped-devices))
        (file-system
         (mount-point "/boot/efi")
         (device (file-system-label "ESP"))
         (type "vfat"))
        %base-file-systems))

(swap-devices (list (swap-space (target (file-system-label "swap")))))
