;; Legacy BIOS VM: msdos partition table, unencrypted ext4 root and swap.

(disk
 (device "/dev/vda")
 (type 'msdos)
 (partitions
  (list (partition
         (label "swap")
         (size "2G")
         (type 'linux-swap))
        (partition
         (label "root")
         (size 'rest)
         (type 'ext4)
         (mount-point "/")))))
