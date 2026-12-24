;;; parti --- declarative disk layouts for GNU Guix System
;;; SPDX-License-Identifier: MIT
;;;
;;; Generate the operating-system fields that match a disk layout:
;;; bootloader, mapped-devices, file-systems and swap-devices.  The result
;;; is plain S-expressions, so this needs no Guix; (parti guix) turns
;;; them into records when Guix is available.

(define-module (parti os-config)
  #:use-module (parti dsl)
  #:use-module (parti layout)
  #:use-module ((srfi srfi-1) #:hide (partition))
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-11)
  #:use-module (ice-9 pretty-print)
  #:use-module (ice-9 format)
  #:export (bootloader-sexp
            mapped-device-sexps
            file-system-sexps
            swap-space-sexps
            os-config-fields
            os-config-warnings
            write-os-config))

(define (efi-mount-point layout)
  (any (match-lambda
         ((mount-point _ _ _ fs)
          (and (eq? (fs-type fs) 'efi) mount-point)))
       (mount-entries layout)))

(define (root-disk layout)
  "Return the disk holding the root file system, or the first disk."
  (let ((root-fs (any (match-lambda
                        (("/" _ _ _ fs) fs)
                        (_ #f))
                      (mount-entries layout))))
    (or (and root-fs
             (find (lambda (d)
                     (any (lambda (p)
                            (let loop ((node (part-content p)))
                              (cond ((eq? node root-fs) #t)
                                    ((luks? node) (loop (luks-content node)))
                                    ((vg? node)
                                     (any (lambda (lv) (eq? (lv-content lv) root-fs))
                                          (vg-volumes node)))
                                    (else #f))))
                          (ndisk-parts d)))
                   (layout-disks layout)))
        (first (layout-disks layout)))))

(define (bootloader-sexp layout)
  "Return a bootloader-configuration expression: GRUB for EFI when there is
an EFI system partition, GRUB for BIOS otherwise."
  (match (efi-mount-point layout)
    ((? string? esp)
     `(bootloader-configuration
       (bootloader grub-efi-bootloader)
       (targets (list ,esp))))
    (#f
     `(bootloader-configuration
       (bootloader grub-bootloader)
       (targets (list ,(ndisk-device (root-disk layout))))))))

(define (mapped-device-sexps layout)
  "Return mapped-device expressions, LUKS volumes before the volume groups
they may contain."
  (append
   (map (lambda (luks)
          `(mapped-device
            (source (uuid ,(luks-uuid luks)))
            (target ,(luks-name luks))
            (type luks-device-mapping)))
        (layout-luks-volumes layout))
   (map (lambda (vg)
          `(mapped-device
            (source ,(vg-name vg))
            (targets (list ,@(map lv-dm-name (vg-volumes vg))))
            (type lvm-device-mapping)))
        (layout-volume-groups layout))))

(define (file-system-sexps layout)
  "Return file-system expressions; those on mapped devices depend on the
operating system's mapped-devices field."
  (map (match-lambda
         ((mount-point device type options fs)
          (let-values (((flags data fields)
                        (split-mount-options
                         (if options (string-split options #\,) '()))))
            `(file-system
              (mount-point ,mount-point)
              (device ,(fs-guix-device fs))
              (type ,type)
              ,@(if (null? flags) '() `((flags ',flags)))
              ,@(if (null? data) '() `((options ,(string-join data ","))))
              ,@fields
              ,@(if (fs-mapped? fs) '((dependencies mapped-devices)) '())))))
       (mount-entries layout)))

(define (swap-space-sexps layout)
  (map (lambda (fs)
         `(swap-space
           (target ,(fs-guix-device fs))
           ,@(if (fs-mapped? fs) '((dependencies mapped-devices)) '())))
       (layout-swaps layout)))

(define (os-config-fields layout)
  "Return the operating-system fields for LAYOUT, in the order they must
appear (file-systems and swap-devices refer to mapped-devices)."
  (let ((mapped (mapped-device-sexps layout))
        (swaps (swap-space-sexps layout)))
    `((bootloader ,(bootloader-sexp layout))
      ,@(if (null? mapped) '() `((mapped-devices (list ,@mapped))))
      (file-systems (cons* ,@(file-system-sexps layout) %base-file-systems))
      ,@(if (null? swaps) '() `((swap-devices (list ,@swaps)))))))

(define (os-config-warnings layout)
  "Return a list of strings about likely mistakes in LAYOUT."
  (let ((entries (mount-entries layout)))
    (append
     (if (assoc "/" entries) '() '("no file system is mounted on /"))
     (if (efi-mount-point layout)
         '()
         (filter-map
          (lambda (d)
            (and (eq? (ndisk-type d) 'gpt)
                 (eq? d (root-disk layout))
                 (not (any (compose bios-boot? part-content) (ndisk-parts d)))
                 (format #f "disk ~a is GPT without an EFI system partition \
or a 'bios-boot partition; GRUB cannot be installed on it" (ndisk-name d))))
          (layout-disks layout))))))

(define* (write-os-config layout #:key (port (current-output-port))
                          (source #f))
  "Write the operating-system fields for LAYOUT to PORT as Scheme."
  (format port ";; operating-system fields for the disk layout~@[ in ~a~].~%"
          source)
  (format port ";; Put them into your (operating-system ...) in this order, \
and add\n;; (use-modules (gnu)) at the top of the file.~%")
  (for-each (lambda (w) (format port ";; WARNING: ~a~%" w))
            (os-config-warnings layout))
  (for-each (lambda (field)
              (newline port)
              (pretty-print field port #:width 79))
            (os-config-fields layout)))
