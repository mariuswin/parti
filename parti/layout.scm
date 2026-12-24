;;; parti --- declarative disk layouts for GNU Guix System
;;; SPDX-License-Identifier: MIT
;;;
;;; Validate disk descriptions and turn them into a normalized tree in which
;;; every block device has a concrete file name, every LUKS volume a UUID, and
;;; every partition its start and end offsets.  The format, mount and
;;; os-config back ends all work on this tree.

(define-module (parti layout)
  #:use-module (parti dsl)
  #:use-module ((srfi srfi-1) #:hide (partition))
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-26)
  #:use-module (ice-9 match)
  #:use-module (ice-9 regex)
  #:use-module (rnrs bytevectors)
  #:export (disks->layout
            split-mount-options
            load-disk-file
            read-disks

            layout?
            layout-disks

            ndisk?
            ndisk-name
            ndisk-device
            ndisk-type
            ndisk-parts

            part?
            part-number
            part-name
            part-start
            part-end
            part-kind
            part-device
            part-content

            fs?
            fs-type
            fs-label
            fs-mount-point
            fs-mount-options
            fs-subvolumes
            fs-format-options
            fs-device
            fs-guix-device
            fs-mapped?

            luks?
            luks-name
            luks-uuid
            luks-format-options
            luks-passphrase-file
            luks-device
            luks-content

            vg?
            vg-name
            vg-pv-device
            vg-volumes

            lv?
            lv-name
            lv-size
            lv-device
            lv-dm-name
            lv-content

            bios-boot?

            partition-device-name
            parse-size
            derive-uuid
            fs-mount-type
            mount-entries
            layout-luks-volumes
            layout-volume-groups
            layout-swaps))

;;;
;;; Normalized tree.
;;;

(define-record-type <layout>
  (make-layout disks)
  layout?
  (disks layout-disks))

(define-record-type <ndisk>
  (make-ndisk name device type parts)
  ndisk?
  (name ndisk-name)
  (device ndisk-device)
  (type ndisk-type)
  (parts ndisk-parts))

(define-record-type <part>
  (make-part number name start end kind device content)
  part?
  (number part-number)
  (name part-name)                      ;GPT partition name or #f
  (start part-start)                    ;MiB
  (end part-end)                        ;MiB or 'rest
  (kind part-kind)                      ;the DSL partition type
  (device part-device)
  (content part-content))               ;fs, luks, vg or bios-boot

;; A file system (or swap area) on DEVICE.  GUIX-DEVICE is the expression to
;; use as 'device' in a Guix <file-system> or 'target' in a <swap-space>.
;; MAPPED? is true when DEVICE only exists after a mapped device is opened.
(define-record-type <fs>
  (make-fs type label mount-point mount-options subvolumes format-options
           device guix-device mapped?)
  fs?
  (type fs-type)
  (label fs-label)
  (mount-point fs-mount-point)
  (mount-options fs-mount-options)
  (subvolumes fs-subvolumes)
  (format-options fs-format-options)
  (device fs-device)
  (guix-device fs-guix-device)
  (mapped? fs-mapped?))

(define-record-type <luks>
  (make-luks name uuid format-options passphrase-file device content)
  luks?
  (name luks-name)
  (uuid luks-uuid)
  (format-options luks-format-options)
  (passphrase-file luks-passphrase-file)
  (device luks-device)                  ;the encrypted partition
  (content luks-content))               ;fs or vg on /dev/mapper/NAME

(define-record-type <vg>
  (make-vg name pv-device volumes)
  vg?
  (name vg-name)
  (pv-device vg-pv-device)
  (volumes vg-volumes))

(define-record-type <lv>
  (make-lv name size device dm-name content)
  lv?
  (name lv-name)
  (size lv-size)                        ;string for lvcreate, or 'rest
  (device lv-device)                    ;/dev/VG/LV
  (dm-name lv-dm-name)                  ;VG-LV as in /dev/mapper
  (content lv-content))

(define-record-type <bios-boot>
  (make-bios-boot)
  bios-boot?)

;;;
;;; Helpers.
;;;

(define (partition-device-name device number)
  "Return the file name of partition NUMBER of the disk DEVICE."
  (cond ((string-match "^/dev/disk/by-(id|path|diskseq)/" device)
         (string-append device "-part" (number->string number)))
        ((char-numeric? (string-ref device (- (string-length device) 1)))
         (string-append device "p" (number->string number)))
        (else
         (string-append device (number->string number)))))

(define (parse-size size)
  "Return SIZE in MiB, or 'rest.  SIZE is 'rest, \"100%\", or a string such
as \"512M\", \"512MiB\", \"20G\", \"1T\"."
  (cond ((memq size '(rest 100%)) 'rest)
        ((and (string? size) (string=? size "100%")) 'rest)
        ((and (string? size)
              (string-match "^([0-9]+)(M|MiB|G|GiB|T|TiB)$" size))
         => (lambda (m)
              (let ((n (string->number (match:substring m 1)))
                    (unit (match:substring m 2)))
                (when (zero? n)
                  (disko-error "size ~s must not be zero" size))
                (* n (cond ((string-prefix? "M" unit) 1)
                           ((string-prefix? "G" unit) 1024)
                           (else (* 1024 1024)))))))
        (else
         (disko-error "invalid size ~s (use e.g. \"512M\", \"20G\" or 'rest)"
                      size))))

(define (mib->lvm-size mib)
  (if (zero? (modulo mib 1024))
      (string-append (number->string (quotient mib 1024)) "G")
      (string-append (number->string mib) "M")))

;; FNV-1a, 64 bits.
(define (fnv1a-64 str seed)
  (let loop ((bytes (bytevector->u8-list (string->utf8 (string-append seed str))))
             (h #xcbf29ce484222325))
    (match bytes
      (() h)
      ((b rest ...)
       (loop rest (modulo (* (logxor h b) #x100000001b3)
                          (expt 2 64)))))))

(define (derive-uuid str)
  "Return a version-4-shaped UUID string derived deterministically from STR,
so that the format step and the generated Guix configuration agree on it
without reading the disk."
  (let* ((hex (string-append
               (string-pad (number->string (fnv1a-64 str "parti/a") 16)
                           16 #\0)
               (string-pad (number->string (fnv1a-64 str "parti/b") 16)
                           16 #\0)))
         (chars (string->list hex)))
    ;; Version nibble 4, variant 10xx.
    (list-set! chars 12 #\4)
    (list-set! chars 16
               (string-ref "89ab"
                           (modulo (string->number (string (list-ref chars 16))
                                                   16)
                                   4)))
    (let ((hex (list->string chars)))
      (string-append (substring hex 0 8) "-" (substring hex 8 12) "-"
                     (substring hex 12 16) "-" (substring hex 16 20) "-"
                     (substring hex 20 32)))))

(define (dm-escape name)
  "Device-mapper doubles dashes in LVM names: vg-0/root is vg--0-root."
  (regexp-substitute/global #f "-" name 'pre "--" 'post))

(define (fs-mount-type type)
  "Return the file system type string used by mount(8) and Guix."
  (case type
    ((efi vfat) "vfat")
    ((linux-swap) "swap")
    (else (symbol->string type))))

;; Maximum label lengths enforced by the mkfs tools.
(define (max-label-length type)
  (case type
    ((efi vfat) 11)
    ((ext4 linux-swap) 16)
    ((xfs) 12)
    ((btrfs) 255)
    (else 255)))

(define name-rx (make-regexp "^[A-Za-z0-9_.+-]+$"))

(define (check-name what name)
  (unless (and (string? name) (regexp-exec name-rx name)
               (not (string-prefix? "-" name)))
    (disko-error "~a ~s: use only letters, digits and _ . + -" what name)))

(define subvolume-rx (make-regexp "^[A-Za-z0-9_.@+-]+(/[A-Za-z0-9_.@+-]+)*$"))

(define (check-subvolume-name where name)
  (unless (and (string? name) (regexp-exec subvolume-rx name)
               (not (any (cut member <> '("." ".."))
                         (string-split name #\/))))
    (disko-error "~a: subvolume name ~s: use letters, digits, _ . @ + - \
and / between nested names" where name)))

(define (check-mount-point where mp)
  (when mp
    (unless (and (string? mp) (string-prefix? "/" mp))
      (disko-error "~a: mount point ~s must be an absolute file name"
                   where mp))))

(define (check-options where options)
  (unless (and (list? options) (every string? options))
    (disko-error "~a: options must be a list of strings, got ~s"
                 where options)))

;;;
;;; Normalization.
;;;

(define* (make-filesystem-node where type label mount-point mount-options
                               subvolumes format-options device
                               #:key mapped?)
  "Validate and return an <fs>.  Plain partitions are referred to by label
in the Guix configuration; mapped devices by their /dev/mapper name."
  (unless (memq type %filesystem-types)
    (disko-error "~a: unknown file system type '~a' (known: ~{~a~^, ~})"
                 where type %filesystem-types))
  (check-mount-point where mount-point)
  (check-options where mount-options)
  (check-options where format-options)
  (when (and (eq? type 'linux-swap) mount-point)
    (disko-error "~a: swap has no mount point" where))
  (when (and (pair? subvolumes) (not (eq? type 'btrfs)))
    (disko-error "~a: subvolumes need a btrfs file system" where))
  (for-each (lambda (sv)
              (unless (subvolume? sv)
                (disko-error "~a: subvolumes must be (subvolume ...) records"
                             where))
              (check-subvolume-name where (subvolume-name sv))
              (check-mount-point where (subvolume-mount-point sv))
              (check-options where (subvolume-mount-options sv)))
            subvolumes)
  (let ((label (or label (and (eq? type 'efi) "ESP"))))
    (when label
      (unless (string? label)
        (disko-error "~a: label must be a string" where))
      (when (> (string-length label) (max-label-length type))
        (disko-error "~a: label ~s is longer than ~a characters, the limit for ~a"
                     where label (max-label-length type) type)))
    (when (and (not mapped?) (not label))
      (disko-error "~a: a ~a file system on a plain partition needs a label \
(it is referred to by label in the Guix configuration)" where type))
    (make-fs type label
             (or mount-point (and (eq? type 'efi) "/boot/efi"))
             mount-options subvolumes format-options
             device
             (if mapped?
                 device
                 `(file-system-label ,label))
             mapped?)))

(define (lvm-group->vg where group pv-device mapped?)
  (unless (lvm-group? group)
    (disko-error "~a: content must be an (lvm-group ...)" where))
  (let ((name (lvm-group-name group))
        (volumes (lvm-group-volumes group)))
    (check-name "volume group" name)
    (when (null? volumes)
      (disko-error "volume group ~s has no logical volumes" name))
    (let loop ((volumes volumes) (result '()))
      (match volumes
        (() (make-vg name pv-device (reverse result)))
        ((lv rest ...)
         (unless (logical-volume? lv)
           (disko-error "volume group ~s: volumes must be (logical-volume ...) \
records" name))
         (let* ((lv-name (logical-volume-name lv))
                (where (format #f "logical volume ~a/~a" name lv-name))
                (size (parse-size (logical-volume-size lv)))
                (device (string-append "/dev/mapper/"
                                       (dm-escape name) "-" (dm-escape lv-name))))
           (check-name "logical volume" lv-name)
           (when (and (eq? size 'rest) (pair? rest))
             (disko-error "~a: only the last logical volume may use 'rest"
                          where))
           (loop rest
                 (cons (make-lv lv-name
                                (if (eq? size 'rest) 'rest (mib->lvm-size size))
                                (string-append "/dev/" name "/" lv-name)
                                (string-append (dm-escape name) "-"
                                               (dm-escape lv-name))
                                (make-filesystem-node
                                 where
                                 (logical-volume-type lv)
                                 (logical-volume-label lv)
                                 (logical-volume-mount-point lv)
                                 (logical-volume-mount-options lv)
                                 (logical-volume-subvolumes lv)
                                 (logical-volume-format-options lv)
                                 device
                                 #:mapped? #t))
                       result))))))))

(define (content->node where content device)
  "Normalize CONTENT (a <filesystem> or <lvm-group>) living on DEVICE, which
is a mapped device."
  (cond ((filesystem? content)
         (make-filesystem-node where
                               (filesystem-type content)
                               (filesystem-label content)
                               (filesystem-mount-point content)
                               (filesystem-mount-options content)
                               (filesystem-subvolumes content)
                               (filesystem-format-options content)
                               device
                               #:mapped? #t))
        ((lvm-group? content)
         (lvm-group->vg where content device #t))
        (else
         (disko-error "~a: content must be a (filesystem ...) or (lvm-group ...)"
                      where))))

(define (partition->content disk p device)
  "Return the normalized content of partition P on DEVICE."
  (let* ((type (partition-type p))
         (label (partition-label p))
         (where (format #f "disk ~a, partition ~a" (disk-name disk)
                        (or label device)))
         (encrypted? (or (eq? type 'luks) (partition-encrypted? p)))
         (fs-label (or (partition-fs-label p) label)))
    (define (plain-content mapped-device)
      ;; What the partition (or its LUKS mapping) holds.
      (case type
        ((lvm)
         (lvm-group->vg where (partition-content p)
                        (or mapped-device device) (and mapped-device #t)))
        ((luks)
         (unless (partition-content p)
           (disko-error "~a: a 'luks partition needs a content field" where))
         (content->node where (partition-content p) mapped-device))
        (else
         (when (partition-content p)
           (disko-error "~a: only 'luks and 'lvm partitions take a content field"
                        where))
         (make-filesystem-node where type fs-label
                               (partition-mount-point p)
                               (partition-mount-options p)
                               (partition-subvolumes p)
                               (partition-format-options p)
                               (or mapped-device device)
                               #:mapped? (and mapped-device #t)))))
    (cond ((eq? type 'bios-boot)
           (when (or (partition-encrypted? p) (partition-mount-point p)
                     (partition-content p))
             (disko-error "~a: a 'bios-boot partition holds nothing" where))
           (make-bios-boot))
          ((and encrypted? (eq? type 'efi))
           (disko-error "~a: the EFI system partition cannot be encrypted"
                        where))
          (encrypted?
           (let ((name (or (partition-luks-name p)
                           (and label (string-append "crypt" label))
                           (disko-error "~a: encrypted partition needs a \
luks-name or a label" where))))
             (check-name "luks-name" name)
             (check-options where (partition-luks-format-options p))
             (when (and (eq? type 'luks)
                        (or (partition-mount-point p)
                            (pair? (partition-subvolumes p))))
               (disko-error "~a: put mount-point and subvolumes into the \
content of a 'luks partition" where))
             (make-luks name
                        (or (partition-luks-uuid p)
                            (derive-uuid (string-append (disk-device disk) ":"
                                                        name)))
                        (partition-luks-format-options p)
                        (partition-passphrase-file p)
                        device
                        (plain-content (string-append "/dev/mapper/" name)))))
          (else (plain-content #f)))))

(define (parted-kind type)
  (unless (memq type (append %filesystem-types '(luks lvm bios-boot)))
    (disko-error "unknown partition type '~a' (known: ~{~a~^, ~})" type
                 (append %filesystem-types '(luks lvm bios-boot))))
  type)

(define (disk->ndisk d)
  (unless (disk? d)
    (disko-error "expected a (disk ...) record, got ~s" d))
  (let* ((device (disk-device d))
         (_ (unless (and (string? device) (string-prefix? "/dev/" device))
              (disko-error "disk device ~s must be a file name under /dev"
                           device)))
         (name (or (disk-name d) (basename device)))
         (d (if (disk-name d)
                d
                (disk (name name) (device device) (type (disk-type d))
                      (partitions (disk-partitions d)))))
         (type (disk-type d))
         (partitions (disk-partitions d)))
    (unless (memq type '(gpt msdos))
      (disko-error "disk ~a: type must be 'gpt or 'msdos, got ~s" name type))
    (when (null? partitions)
      (disko-error "disk ~a: no partitions" name))
    (when (and (eq? type 'msdos) (> (length partitions) 4))
      (disko-error "disk ~a: msdos tables hold at most 4 primary partitions"
                   name))
    (let loop ((partitions partitions) (number 1) (start 1) (result '()))
      (match partitions
        (() (make-ndisk name device type (reverse result)))
        ((p rest ...)
         (unless (partition? p)
           (disko-error "disk ~a: partitions must be (partition ...) records"
                        name))
         (let* ((kind (parted-kind (partition-type p)))
                (size (parse-size (partition-size p)))
                (end (if (eq? size 'rest) 'rest (+ start size)))
                (dev (partition-device-name device number))
                (label (partition-label p)))
           (when (and (eq? size 'rest) (pair? rest))
             (disko-error "disk ~a: only the last partition may use 'rest" name))
           (when (and (eq? kind 'bios-boot) (eq? type 'msdos))
             (disko-error "disk ~a: 'bios-boot partitions are for GPT disks"
                          name))
           (when (and label (not (string? label)))
             (disko-error "disk ~a: partition label must be a string" name))
           (loop rest (+ number 1) end
                 (cons (make-part number
                                  (and (eq? type 'gpt)
                                       (or label
                                           (string-append name "-"
                                                          (number->string number))))
                                  start end kind dev
                                  (partition->content d p dev))
                       result))))))))

;;;
;;; Walking the tree.
;;;

(define (node-fold proc init node)
  "Fold PROC over NODE and the nodes it contains, parents first."
  (let ((acc (proc node init)))
    (cond ((luks? node) (node-fold proc acc (luks-content node)))
          ((vg? node)
           (fold (lambda (lv acc) (node-fold proc acc (lv-content lv)))
                 acc (vg-volumes node)))
          (else acc))))

(define (layout-nodes layout)
  (reverse
   (fold (lambda (d acc)
           (fold (lambda (p acc)
                   (node-fold cons acc (part-content p)))
                 acc (ndisk-parts d)))
         '() (layout-disks layout))))

(define (layout-luks-volumes layout)
  (filter luks? (layout-nodes layout)))

(define (layout-volume-groups layout)
  (filter vg? (layout-nodes layout)))

(define (layout-filesystems layout)
  (filter fs? (layout-nodes layout)))

(define (layout-swaps layout)
  (filter (lambda (n) (and (fs? n) (eq? (fs-type n) 'linux-swap)))
          (layout-nodes layout)))

(define (join-options . lists)
  (match (append-map identity lists)
    (() #f)
    (options (string-join options ","))))

(define (mount-entries layout)
  "Return the list of mounts as (MOUNT-POINT DEVICE TYPE OPTIONS FS), OPTIONS
being a string or #f, sorted so that parents come before children."
  (let ((entries
         (append-map
          (lambda (fs)
            (append
             (if (fs-mount-point fs)
                 (list (list (fs-mount-point fs) (fs-device fs)
                             (fs-mount-type (fs-type fs))
                             (join-options (fs-mount-options fs))
                             fs))
                 '())
             (filter-map
              (lambda (sv)
                (and (subvolume-mount-point sv)
                     (list (subvolume-mount-point sv) (fs-device fs)
                           "btrfs"
                           (join-options
                            (list (string-append "subvol="
                                                 (subvolume-name sv)))
                            (fs-mount-options fs)
                            (subvolume-mount-options sv))
                           fs)))
              (fs-subvolumes fs))))
          (filter (lambda (fs) (not (eq? (fs-type fs) 'linux-swap)))
                  (layout-filesystems layout)))))
    (define (depth mp)
      (if (string=? mp "/")
          0
          (length (string-tokenize mp (char-set-complement (char-set #\/))))))
    (stable-sort entries (lambda (a b) (< (depth (car a)) (depth (car b)))))))

;; Guix mounts file systems with mount(2), not mount(8): generic VFS options
;; are flags in the <file-system> record, and only the rest is passed to the
;; file system as its option string.
(define %option->guix-flag
  '(("ro" . read-only) ("nosuid" . no-suid) ("nodev" . no-dev)
    ("noexec" . no-exec) ("noatime" . no-atime) ("nodiratime" . no-diratime)
    ("strictatime" . strict-atime) ("lazytime" . lazy-time)))

;; Kernel or mount(8) defaults: nothing to pass on.
(define %default-options '("rw" "relatime" "defaults" "auto"))

;; mount(8) options that Guix cannot express.
(define %unsupported-options
  '("atime" "diratime" "suid" "dev" "exec" "sync" "async" "dirsync" "mand"
    "nomand" "user" "users" "nouser" "owner" "group" "silent" "loud"
    "nolazytime" "nostrictatime" "norelatime" "_netdev" "x-systemd.automount"))

(define (split-mount-options options)
  "Split OPTIONS, a list of mount(8) option strings, into three values: Guix
mount flags (symbols), the remaining file-system-specific options, and extra
<file-system> fields as (FIELD VALUE) lists for nofail and noauto."
  (let loop ((options options) (flags '()) (rest '()) (fields '()))
    (match options
      (() (values (reverse flags) (reverse rest) (reverse fields)))
      ((o more ...)
       (cond ((assoc o %option->guix-flag)
              => (lambda (pair)
                   (loop more (if (memq (cdr pair) flags) flags
                                  (cons (cdr pair) flags))
                         rest fields)))
             ((member o %default-options) (loop more flags rest fields))
             ((string=? o "nofail")
              (loop more flags rest (cons '(mount-may-fail? #t) fields)))
             ((string=? o "noauto")
              (loop more flags rest (cons '(mount? #f) fields)))
             ((or (member o %unsupported-options) (string-prefix? "x-" o))
              (disko-error "mount option ~s cannot be expressed in a Guix \
file-system declaration" o))
             (else (loop more flags (cons o rest) fields)))))))

(define (check-unique what items)
  (let loop ((items items) (seen '()))
    (match items
      (() #t)
      ((x rest ...)
       (when (member x seen)
         (disko-error "~a ~s is used more than once" what x))
       (loop rest (cons x seen))))))

(define (disks->layout disks)
  "Validate DISKS, a <disk> or a list of them, and return a <layout>."
  (let* ((disks (if (disk? disks) (list disks) disks))
         (checked (unless (and (list? disks) (pair? disks))
              (disko-error "the disk file must evaluate to a (disk ...) or a \
non-empty list of them")))
         (layout (make-layout (map disk->ndisk disks))))
    (check-unique "disk" (map ndisk-device (layout-disks layout)))
    (check-unique "disk name" (map ndisk-name (layout-disks layout)))
    (check-unique "mount point" (map car (mount-entries layout)))
    (for-each (match-lambda
                ((mount-point _ _ options _)
                 (when options
                   (catch 'disko-error
                     (lambda ()
                       (split-mount-options (string-split options #\,)))
                     (lambda (key message)
                       (disko-error "~a: ~a" mount-point message))))))
              (mount-entries layout))
    (check-unique "luks-name" (map luks-name (layout-luks-volumes layout)))
    (check-unique "volume group" (map vg-name (layout-volume-groups layout)))
    (check-unique "file system label"
                  (filter-map (lambda (fs)
                                (and (not (fs-mapped? fs)) (fs-label fs)))
                              (layout-filesystems layout)))
    layout))

;;;
;;; Loading disk files.
;;;

(define (make-disk-module)
  (let ((m (make-fresh-user-module)))
    (module-use! m (resolve-interface '(parti dsl)))
    m))

(define (load-disk-file file)
  "Evaluate FILE in a fresh module that sees the DSL and return its value,
a <disk> or a list of them."
  (unless (file-exists? file)
    (disko-error "~a: no such file" file))
  (let ((module (make-disk-module)))
    (call-with-input-file file
      (lambda (port)
        (let loop ((value *unspecified*))
          (let ((form (read port)))
            (if (eof-object? form)
                value
                (loop (eval form module)))))))))

(define (read-disks file)
  "Load FILE and return its validated <layout>."
  (disks->layout (load-disk-file file)))
