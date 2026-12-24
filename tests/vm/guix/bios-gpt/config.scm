;; Install test: storage fields come from disk.scm through (parti guix).
(use-modules (gnu) (parti guix))

(define disks
  (load-disks (string-append (dirname (current-filename)) "/disk.scm")))

(operating-system
  (host-name "parti-test")
  (timezone "Etc/UTC")
  (locale "en_US.utf8")
  (kernel-arguments '("console=ttyS0,115200"))
  (bootloader (disks-bootloader disks))
  (file-systems (append (disks-file-systems disks) %base-file-systems))
  (services %base-services))
