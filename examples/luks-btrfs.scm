;; UEFI laptop: EFI system partition, encrypted btrfs root with subvolumes,
;; separate swap partition.

(disk
 (name "main")
 (device "/dev/nvme0n1")
 (type 'gpt)
 (partitions
  (list (partition
         (label "ESP")
         (size "512M")
         (type 'efi)
         (mount-point "/boot/efi"))
        (partition
         (label "swap")
         (size "8G")
         (type 'linux-swap))
        (partition
         (label "root")
         (size 'rest)
         (type 'luks)
         (luks-name "cryptroot")
         (content
          (filesystem
           (type 'btrfs)
           (label "root")
           (mount-options '("compress=zstd"))
           (subvolumes
            (list (subvolume (name "@root") (mount-point "/"))
                  (subvolume (name "@home") (mount-point "/home")
                             (mount-options '("noatime")))))))))))
