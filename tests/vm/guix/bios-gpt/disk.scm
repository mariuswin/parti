;; Install test: legacy BIOS on a GPT disk (bios-boot partition for GRUB),
;; ext4 root and xfs /home.
(disk
 (device "/dev/vda")
 (partitions
  (list (partition (size "1M") (type 'bios-boot))
        (partition (label "root") (size "14G") (type 'ext4) (mount-point "/"))
        (partition (label "home") (size 'rest) (type 'xfs)
                   (mount-point "/home")
                   (mount-options '("noatime"))))))
