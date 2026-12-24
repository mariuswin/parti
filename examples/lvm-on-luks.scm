;; UEFI machine: EFI system partition and one LUKS volume holding an LVM
;; volume group with swap, root and home.

(disk
 (name "main")
 (device "/dev/sda")
 (type 'gpt)
 (partitions
  (list (partition
         (label "ESP")
         (size "1G")
         (type 'efi)
         (mount-point "/boot/efi"))
        (partition
         (label "system")
         (size 'rest)
         (type 'luks)
         (luks-name "cryptsystem")
         (content
          (lvm-group
           (name "vg0")
           (volumes
            (list (logical-volume (name "swap") (size "8G") (type 'linux-swap))
                  (logical-volume (name "root") (size "60G") (type 'ext4)
                                  (mount-point "/"))
                  (logical-volume (name "home") (size 'rest) (type 'ext4)
                                  (mount-point "/home"))))))))))
