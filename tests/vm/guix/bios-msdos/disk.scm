;; Install test: legacy BIOS, msdos table, swap and ext4 root.
(disk
 (device "/dev/vda")
 (type 'msdos)
 (partitions
  (list (partition (label "swap") (size "1G") (type 'linux-swap))
        (partition (label "root") (size 'rest) (type 'ext4)
                   (mount-point "/")))))
