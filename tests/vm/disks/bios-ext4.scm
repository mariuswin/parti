;; VM test: msdos table, swap and ext4 root.
(disk
 (device "/dev/vdb")
 (type 'msdos)
 (partitions
  (list (partition (label "swap") (size "256M") (type 'linux-swap))
        (partition (label "root") (size 'rest) (type 'ext4)
                   (mount-point "/")))))
