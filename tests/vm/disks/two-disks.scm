;; VM test: encrypted ext4 root via the 'encrypted' shorthand on the first
;; disk, LVM directly on a partition of the second.
(list
 (disk
  (name "system")
  (device "/dev/vdb")
  (partitions
   (list (partition (label "ESP") (size "256M") (type 'efi))
         (partition (label "root") (size 'rest) (type 'ext4)
                    (mount-point "/")
                    (encrypted #t)
                    (luks-format-options '("--type" "luks2" "--pbkdf" "pbkdf2"
                                           "--iter-time" "200"))
                    (passphrase-file "/tmp/parti.key")))))
 (disk
  (name "data")
  (device "/dev/vdc")
  (partitions
   (list (partition
          (label "data") (size 'rest) (type 'lvm)
          (content
           (lvm-group
            (name "data")
            (volumes
             (list (logical-volume (name "srv") (size "1G") (type 'xfs)
                                   (mount-point "/srv"))
                   (logical-volume (name "backup") (size 'rest) (type 'btrfs)
                                   (mount-point "/var/backup")))))))))))
