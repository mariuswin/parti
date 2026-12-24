;;; Integration test against real Guix records (no daemon needed):
;;;   guix repl -L . -- tests/guix.scm
;;; For every example, the os-config fixture text is spliced into an
;;; operating-system declaration and evaluated; then the same layout goes
;;; through the (guix-disko guix) API.
;;; SPDX-License-Identifier: MIT

(use-modules (gnu)
             (gnu system)
             (gnu system file-systems)
             (gnu system mapped-devices)
             (gnu bootloader)
             (guix-disko layout)
             (guix-disko guix)
             ((srfi srfi-1) #:hide (partition))
             (srfi srfi-26)
             (srfi srfi-64)
             (ice-9 ftw)
             (ice-9 match))

(define (read-all file)
  (call-with-input-file file
    (lambda (port)
      (let loop ((forms '()))
        (match (read port)
          ((? eof-object?) (reverse forms))
          (form (loop (cons form forms))))))))

(define (os-from-fields fields)
  (eval `(operating-system
           (host-name "guix-disko-test")
           (timezone "Etc/UTC")
           (locale "en_US.utf8")
           ,@fields)
        (let ((m (make-fresh-user-module)))
          (module-use! m (resolve-interface '(gnu)))
          m)))

(define (own-file-systems os)
  (remove (lambda (fs) (member fs %base-file-systems))
          (operating-system-file-systems os)))

(define (examples)
  (sort (scandir "examples" (lambda (f) (string-suffix? ".scm" f))) string<?))

(test-begin "guix-disko-guix")

(for-each
 (lambda (example)
   (let* ((base (basename example ".scm"))
          (layout (read-disks (string-append "examples/" example)))
          (os (os-from-fields
               (read-all (string-append "tests/fixtures/" base ".os-config.scm"))))
          (expected-mounts (map car (mount-entries layout))))
     (test-group base
       (test-assert "evaluates to an operating-system" (operating-system? os))
       (test-equal "file systems"
         expected-mounts
         (map file-system-mount-point (own-file-systems os)))
       (test-equal "mapped devices"
         (+ (length (layout-luks-volumes layout))
            (length (layout-volume-groups layout)))
         (length (operating-system-mapped-devices os)))
       (test-equal "swap devices"
         (length (layout-swaps layout))
         (length (operating-system-swap-devices os)))
       (test-assert "mapped-device dependencies are the mapped devices"
         (every (lambda (fs)
                  (every (cut memq <> (operating-system-mapped-devices os))
                         (file-system-dependencies fs)))
                (own-file-systems os)))
       (test-assert "boot mapped devices are known"
         (list? (operating-system-boot-mapped-devices os)))
       (test-assert "bootloader"
         (memq (bootloader-name
                (bootloader-configuration-bootloader
                 (operating-system-bootloader os)))
               '(grub grub-efi)))

       ;; The same through the API meant for config.scm.
       (let ((api-os (operating-system
                       (inherit os)
                       (bootloader (disks-bootloader layout))
                       (mapped-devices (disks-mapped-devices layout))
                       (file-systems (append (disks-file-systems layout)
                                             %base-file-systems))
                       (swap-devices (disks-swap-devices layout)))))
         (test-equal "API: file systems" expected-mounts
           (map file-system-mount-point (own-file-systems api-os)))
         (test-equal "API: devices match the printed config"
           (map file-system-device (own-file-systems os))
           (map file-system-device (own-file-systems api-os)))
         (test-assert "API: dependencies are the same objects"
           (every (lambda (fs)
                    (every (cut memq <> (operating-system-mapped-devices api-os))
                           (file-system-dependencies fs)))
                  (own-file-systems api-os)))))))
 (examples))

(test-group "examples/system/config.scm"
  (let ((os (load (string-append (getcwd) "/examples/system/config.scm"))))
    (test-assert "is an operating-system" (operating-system? os))
    (test-equal "root is the btrfs subvolume on the LUKS volume"
      '("/dev/mapper/cryptroot" "subvol=@root,compress=zstd")
      (let ((root (find (lambda (fs) (string=? "/" (file-system-mount-point fs)))
                        (operating-system-file-systems os))))
        (list (file-system-device root) (file-system-options root))))
    (test-equal "LUKS source is the UUID passed to luksFormat"
      (luks-uuid (first (layout-luks-volumes
                         (read-disks "examples/luks-btrfs.scm"))))
      (uuid->string (mapped-device-source
                     (first (operating-system-mapped-devices os)))))))

(define failures (test-runner-fail-count (test-runner-current)))
(test-end "guix-disko-guix")
(exit (zero? failures))
