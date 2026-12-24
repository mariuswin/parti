;; operating-system fields for the disk layout in examples/lvm-on-luks.scm.
;; Put them into your (operating-system ...) in this order, and add
;; (use-modules (gnu)) at the top of the file.

(bootloader
 (bootloader-configuration
  (bootloader grub-efi-bootloader)
  (targets (list "/boot/efi"))))

(mapped-devices
 (list (mapped-device
        (source (uuid "fb83267c-9699-496d-905f-774d202b092c"))
        (target "cryptsystem")
        (type luks-device-mapping))
       (mapped-device
        (source "vg0")
        (targets (list "vg0-swap" "vg0-root" "vg0-home"))
        (type lvm-device-mapping))))

(file-systems
 (cons* (file-system
         (mount-point "/")
         (device "/dev/mapper/vg0-root")
         (type "ext4")
         (dependencies mapped-devices))
        (file-system
         (mount-point "/home")
         (device "/dev/mapper/vg0-home")
         (type "ext4")
         (dependencies mapped-devices))
        (file-system
         (mount-point "/boot/efi")
         (device (file-system-label "ESP"))
         (type "vfat"))
        %base-file-systems))

(swap-devices
 (list (swap-space
        (target "/dev/mapper/vg0-swap")
        (dependencies mapped-devices))))
