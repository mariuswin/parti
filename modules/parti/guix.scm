;;; parti --- declarative disk layouts for GNU Guix System
;;; SPDX-License-Identifier: MIT
;;;
;;; Use a disk file directly from an operating-system declaration, so the disk
;;; layout is the single source of truth:
;;;
;;;   (use-modules (gnu) (parti guix))
;;;   (define disks (load-disks "disk.scm"))
;;;   (operating-system
;;;     ...
;;;     (bootloader (disks-bootloader disks))
;;;     (mapped-devices (disks-mapped-devices disks))
;;;     (file-systems (append (disks-file-systems disks) %base-file-systems))
;;;     (swap-devices (disks-swap-devices disks)))
;;;
;;; and run 'guix system -L /path/to/parti/modules ...'.  This module needs Guix;
;;; everything else in parti runs on plain Guile.

(define-module (parti guix)
  #:use-module (parti layout)
  #:use-module (parti os-config)
  #:use-module ((srfi srfi-1) #:hide (partition))
  #:export (load-disks
            disks-bootloader
            disks-mapped-devices
            disks-file-systems
            disks-swap-devices))

(define (guix-environment)
  (let ((module (make-fresh-user-module)))
    (module-use! module (resolve-interface '(gnu)))
    module))

(define (load-disks file)
  "Load and validate the disk file FILE; return a layout for the procedures
below."
  (read-disks file))

(define %mapped-devices (make-weak-key-hash-table))

(define (disks-mapped-devices layout)
  "Return the <mapped-device> list for LAYOUT.  The same list is returned on
every call, so the file systems depending on it refer to the same objects."
  (or (hashq-ref %mapped-devices layout)
      (let ((devices (eval `(list ,@(mapped-device-sexps layout))
                           (guix-environment))))
        (hashq-set! %mapped-devices layout devices)
        devices)))

(define (with-mapped-devices layout sexps)
  ((eval `(lambda (mapped-devices) (list ,@sexps)) (guix-environment))
   (disks-mapped-devices layout)))

(define (disks-file-systems layout)
  "Return the <file-system> list for LAYOUT, without %base-file-systems."
  (with-mapped-devices layout (file-system-sexps layout)))

(define (disks-swap-devices layout)
  "Return the <swap-space> list for LAYOUT."
  (with-mapped-devices layout (swap-space-sexps layout)))

(define (disks-bootloader layout)
  "Return a <bootloader-configuration> for LAYOUT; use (inherit ...) to add
fields such as keyboard-layout."
  (eval (bootloader-sexp layout) (guix-environment)))
