;; Install test: storage fields come from disk.scm through (parti guix).
;; The serial console settings only exist so the test can drive the VM.
(use-modules (gnu) (parti guix))
(use-package-modules linux)

(define disks
  (load-disks (string-append (dirname (current-filename)) "/disk.scm")))

(operating-system
  (host-name "parti-test")
  (timezone "Etc/UTC")
  (locale "en_US.utf8")
  (kernel-arguments '("console=ttyS0,115200"))
  (bootloader (bootloader-configuration
               (inherit (disks-bootloader disks))
               (terminal-outputs '(serial console))
               (terminal-inputs '(serial console))
               (serial-speed 115200)
               (timeout 1)))
  (mapped-devices (disks-mapped-devices disks))
  (file-systems (append (disks-file-systems disks) %base-file-systems))
  (swap-devices (disks-swap-devices disks))
  (packages (cons btrfs-progs %base-packages))
  (services %base-services))
