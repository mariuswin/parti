;; VM test: ESP and LVM on LUKS with swap, ext4 root and xfs home.
(disk
 (name "main")
 (device "/dev/vdb")
 (partitions
  (list (partition (label "ESP") (size "256M") (type 'efi))
        (partition
         (label "system") (size 'rest) (type 'luks)
         (luks-name "cryptsystem")
         (passphrase-file "/tmp/parti.key")
         (luks-format-options '("--type" "luks2" "--pbkdf" "pbkdf2"
                                "--iter-time" "200"))
         (content
          (lvm-group
           (name "vg0")
           (volumes
            (list (logical-volume (name "swap") (size "256M") (type 'linux-swap))
                  (logical-volume (name "root") (size "1G") (type 'ext4)
                                  (mount-point "/"))
                  (logical-volume (name "home") (size 'rest) (type 'xfs)
                                  (mount-point "/home"))))))))))
