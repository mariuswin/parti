;; VM test: GPT disk for BIOS boot (bios-boot partition), ext4 root, a vfat
;; data partition and xfs with mount options.
(disk
 (device "/dev/vdb")
 (partitions
  (list (partition (size "1M") (type 'bios-boot))
        (partition (label "root") (size "1500M") (type 'ext4) (mount-point "/"))
        (partition (label "SHARED") (size "256M") (type 'vfat)
                   (mount-point "/srv/shared"))
        (partition (label "data") (size 'rest) (type 'xfs)
                   (mount-point "/srv/data")
                   (mount-options '("noatime"))))))
