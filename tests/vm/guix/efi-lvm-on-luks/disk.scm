;; Install test: UEFI, LVM on LUKS with swap, ext4 root and xfs home.
(disk
 (name "main")
 (device "/dev/vda")
 (partitions
  (list (partition (label "ESP") (size "512M") (type 'efi))
        (partition
         (label "system") (size 'rest) (type 'luks)
         (luks-name "cryptsystem")
         (passphrase-file "/tmp/parti.key")
         (content
          (lvm-group
           (name "vg0")
           (volumes
            (list (logical-volume (name "swap") (size "1G") (type 'linux-swap))
                  (logical-volume (name "root") (size "12G") (type 'ext4)
                                  (mount-point "/"))
                  (logical-volume (name "home") (size 'rest) (type 'xfs)
                                  (mount-point "/home"))))))))))
