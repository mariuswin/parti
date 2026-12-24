;; VM test: ESP, swap, LUKS (default options) with btrfs subvolumes.
(disk
 (name "main")
 (device "/dev/vdb")
 (partitions
  (list (partition (label "ESP") (size "256M") (type 'efi))
        (partition (label "swap") (size "256M") (type 'linux-swap))
        (partition
         (label "root") (size 'rest) (type 'luks)
         (luks-name "cryptroot")
         (passphrase-file "/tmp/parti.key")
         (content
          (filesystem
           (type 'btrfs) (label "root")
           (mount-options '("compress=zstd"))
           (subvolumes
            (list (subvolume (name "@root") (mount-point "/"))
                  (subvolume (name "@home") (mount-point "/home")
                             (mount-options '("noatime")))
                  (subvolume (name "@gnu") (mount-point "/gnu"))
                  ;; Created, never mounted.
                  (subvolume (name "@snapshots"))))))))))
