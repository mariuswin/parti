;; operating-system fields for the disk layout in examples/two-disks.scm.
;; Put them into your (operating-system ...) in this order, and add
;; (use-modules (gnu)) at the top of the file.

(bootloader
 (bootloader-configuration
  (bootloader grub-efi-bootloader)
  (targets (list "/boot/efi"))))

(mapped-devices
 (list (mapped-device
        (source (uuid "1447a350-0497-4e99-9347-0826cb6899f2"))
        (target "cryptroot")
        (type luks-device-mapping))
       (mapped-device
        (source "data")
        (targets (list "data-srv" "data-backup"))
        (type lvm-device-mapping))))

(file-systems
 (cons* (file-system
         (mount-point "/")
         (device "/dev/mapper/cryptroot")
         (type "ext4")
         (dependencies mapped-devices))
        (file-system
         (mount-point "/srv")
         (device "/dev/mapper/data-srv")
         (type "xfs")
         (dependencies mapped-devices))
        (file-system
         (mount-point "/boot/efi")
         (device (file-system-label "ESP"))
         (type "vfat"))
        (file-system
         (mount-point "/var/backup")
         (device "/dev/mapper/data-backup")
         (type "btrfs")
         (dependencies mapped-devices))
        %base-file-systems))
