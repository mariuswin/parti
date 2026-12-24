;; Two disks: the system disk with an encrypted ext4 root (the 'encrypted'
;; shorthand), and a data disk holding an LVM volume group directly on a
;; partition.  The file evaluates to a list of disks.

(list
 (disk
  (name "system")
  (device "/dev/disk/by-id/nvme-EXAMPLE_SYSTEM")
  (partitions
   (list (partition (label "ESP") (size "512M") (type 'efi))
         (partition (label "root") (size 'rest) (type 'ext4)
                    (mount-point "/")
                    (encrypted #t)
                    (passphrase-file "/tmp/root.key")))))
 (disk
  (name "data")
  (device "/dev/sdb")
  (partitions
   (list (partition
          (label "data")
          (size 'rest)
          (type 'lvm)
          (content
           (lvm-group
            (name "data")
            (volumes
             (list (logical-volume (name "srv") (size "100G") (type 'xfs)
                                   (mount-point "/srv"))
                   (logical-volume (name "backup") (size 'rest) (type 'btrfs)
                                   (mount-point "/var/backup")))))))))))
