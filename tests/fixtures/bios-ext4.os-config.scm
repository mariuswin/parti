;; operating-system fields for the disk layout in examples/bios-ext4.scm.
;; Put them into your (operating-system ...) in this order, and add
;; (use-modules (gnu)) at the top of the file.

(bootloader
 (bootloader-configuration
  (bootloader grub-bootloader)
  (targets (list "/dev/vda"))))

(file-systems
 (cons* (file-system
         (mount-point "/")
         (device (file-system-label "root"))
         (type "ext4"))
        %base-file-systems))

(swap-devices (list (swap-space (target (file-system-label "swap")))))
