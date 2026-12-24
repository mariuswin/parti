;; Install test: UEFI, LUKS2 (default options) with btrfs subvolumes, swap.
(disk
 (name "main")
 (device "/dev/vda")
 (partitions
  (list (partition (label "ESP") (size "512M") (type 'efi))
        (partition (label "swap") (size "1G") (type 'linux-swap))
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
                             (mount-options '("noatime")))))))))))
