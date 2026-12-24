;;; guix-disko --- declarative disk layouts for GNU Guix System
;;; SPDX-License-Identifier: MIT
;;;
;;; The disk description language.  A disk description file evaluates to a
;;; <disk> or a list of <disk>.  Nothing in here depends on Guix, so the whole
;;; tool can run (and be tested) with plain Guile.

(define-module (guix-disko dsl)
  #:use-module (srfi srfi-9)
  #:use-module (ice-9 match)
  #:export (disk
            disk?
            disk-name
            disk-device
            disk-type
            disk-partitions

            partition
            partition?
            partition-label
            partition-size
            partition-type
            partition-mount-point
            partition-mount-options
            partition-fs-label
            partition-subvolumes
            partition-encrypted?
            partition-luks-name
            partition-luks-uuid
            partition-luks-format-options
            partition-passphrase-file
            partition-format-options
            partition-content

            filesystem
            filesystem?
            filesystem-type
            filesystem-label
            filesystem-mount-point
            filesystem-mount-options
            filesystem-subvolumes
            filesystem-format-options

            lvm-group
            lvm-group?
            lvm-group-name
            lvm-group-volumes

            logical-volume
            logical-volume?
            logical-volume-name
            logical-volume-size
            logical-volume-type
            logical-volume-label
            logical-volume-mount-point
            logical-volume-mount-options
            logical-volume-subvolumes
            logical-volume-format-options

            subvolume
            subvolume?
            subvolume-name
            subvolume-mount-point
            subvolume-mount-options

            %default-luks-format-options
            %filesystem-types

            disko-error
            disko-error?))

;;;
;;; Errors.
;;;

(define (disko-error fmt . args)
  "Abort with a user-facing error message."
  (throw 'disko-error (apply format #f fmt args)))

(define (disko-error? key)
  (eq? key 'disko-error))

;;;
;;; A tiny record syntax: (NAME (FIELD VALUE) ...) in any order, unknown
;;; fields are rejected, missing fields take their default, and fields whose
;;; default is %required must be given.
;;;

(define %required (list 'required))

(define (construct-spec name fields defaults make clauses)
  (for-each (match-lambda
              ((field . _)
               (unless (memq field fields)
                 (disko-error "~a: unknown field '~a' (known fields: ~{~a~^, ~})"
                              name field fields))))
            clauses)
  (let loop ((clauses clauses) (seen '()))
    (match clauses
      (() #t)
      (((field . _) rest ...)
       (when (memq field seen)
         (disko-error "~a: field '~a' given twice" name field))
       (loop rest (cons field seen)))))
  (apply make
         (map (lambda (field default)
                (match (assq field clauses)
                  ((_ . value) value)
                  (#f (if (eq? default %required)
                          (disko-error "~a: missing required field '~a'"
                                       name field)
                          default))))
              fields defaults)))

(define-syntax define-spec
  (syntax-rules ()
    ((_ name (type-name make predicate) (field accessor default) ...)
     (begin
       (define-record-type type-name
         (make field ...)
         predicate
         (field accessor) ...)
       (define-syntax name
         (syntax-rules ()
           ((_ (f v) (... ...))
            (construct-spec 'name '(field ...) (list default ...) make
                            (list (cons 'f v) (... ...))))))))))

;;;
;;; The records.
;;;

;; Options passed to 'cryptsetup luksFormat'.  GRUB cannot unlock LUKS2
;; volumes that use argon2, and on Guix System the kernel and initrd live in
;; /gnu/store on the root file system, so an encrypted root must be readable
;; by GRUB: use LUKS2 with PBKDF2.
(define %default-luks-format-options
  '("--type" "luks2" "--pbkdf" "pbkdf2"))

;; File system types that can hold data ('efi is vfat on an EFI system
;; partition).
(define %filesystem-types
  '(efi vfat ext4 btrfs xfs linux-swap))

(define-spec disk
  (<disk> make-disk disk?)
  (name disk-name #f)                   ;string, defaults to device basename
  (device disk-device %required)        ;"/dev/sda", "/dev/disk/by-id/..."
  (type disk-type 'gpt)                 ;'gpt | 'msdos
  (partitions disk-partitions '()))

(define-spec partition
  (<partition> make-partition partition?)
  (label partition-label #f)            ;GPT name, default file system label
  (size partition-size %required)       ;"512M", "20G", 'rest
  (type partition-type %required)       ;'efi 'ext4 'btrfs ... 'luks 'lvm
  (mount-point partition-mount-point #f)
  (mount-options partition-mount-options '())
  (fs-label partition-fs-label #f)      ;file system label, default LABEL
  (subvolumes partition-subvolumes '()) ;btrfs only
  (encrypted partition-encrypted? #f)   ;wrap the content in LUKS
  (luks-name partition-luks-name #f)    ;/dev/mapper/NAME
  (luks-uuid partition-luks-uuid #f)    ;default: derived from the spec
  (luks-format-options partition-luks-format-options
                       %default-luks-format-options)
  (passphrase-file partition-passphrase-file #f) ;else: asked on the tty
  (format-options partition-format-options '())  ;extra mkfs arguments
  (content partition-content #f))       ;<filesystem> or <lvm-group>

(define-spec filesystem
  (<filesystem> make-filesystem filesystem?)
  (type filesystem-type %required)
  (label filesystem-label #f)
  (mount-point filesystem-mount-point #f)
  (mount-options filesystem-mount-options '())
  (subvolumes filesystem-subvolumes '())
  (format-options filesystem-format-options '()))

(define-spec lvm-group
  (<lvm-group> make-lvm-group lvm-group?)
  (name lvm-group-name %required)
  (volumes lvm-group-volumes '()))

(define-spec logical-volume
  (<logical-volume> make-logical-volume logical-volume?)
  (name logical-volume-name %required)
  (size logical-volume-size %required)
  (type logical-volume-type %required)
  (label logical-volume-label #f)
  (mount-point logical-volume-mount-point #f)
  (mount-options logical-volume-mount-options '())
  (subvolumes logical-volume-subvolumes '())
  (format-options logical-volume-format-options '()))

(define-spec subvolume
  (<subvolume> make-subvolume subvolume?)
  (name subvolume-name %required)
  (mount-point subvolume-mount-point #f)
  (mount-options subvolume-mount-options '()))
