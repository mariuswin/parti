;; An operating-system that takes its storage fields straight from a disk
;; file.  Build or install it with the parti checkout on the load path:
;;
;;   guix system init -L /path/to/parti/modules config.scm /mnt
;;
;; Keep config.scm and the disk file next to each other (for example in
;; /etc/guix/ on the installed system) so 'guix system reconfigure' finds both.

(use-modules (gnu)
             (parti guix))
(use-service-modules networking ssh)

(define disks
  (load-disks (string-append (dirname (current-filename))
                             "/../luks-btrfs.scm")))

(operating-system
  (host-name "example")
  (timezone "Europe/Berlin")
  (locale "en_US.utf8")

  (bootloader (disks-bootloader disks))
  (mapped-devices (disks-mapped-devices disks))
  (file-systems (append (disks-file-systems disks)
                        %base-file-systems))
  (swap-devices (disks-swap-devices disks))

  (users (cons (user-account
                (name "alice")
                (group "users")
                (supplementary-groups '("wheel" "netdev" "audio" "video")))
               %base-user-accounts))

  (services (append (list (service dhcpcd-service-type)
                          (service openssh-service-type))
                    %base-services)))
