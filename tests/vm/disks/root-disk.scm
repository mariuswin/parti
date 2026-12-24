;; VM test: points at the disk holding the VM's running root file system.
;; destroy must refuse it.
(disk
 (device "/dev/vda")
 (partitions
  (list (partition (label "x") (size 'rest) (type 'ext4)))))
