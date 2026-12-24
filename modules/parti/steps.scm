;;; parti --- declarative disk layouts for GNU Guix System
;;; SPDX-License-Identifier: MIT
;;;
;;; Turn a <layout> into plans (see (parti plan)) that partition and
;;; format, mount, or unmount the disks, or install Guix System on them.
;;; The mkfs invocations follow the Guix installer (gnu/installer/parted.scm).

(define-module (parti steps)
  #:use-module (parti dsl)
  #:use-module (parti layout)
  #:use-module ((srfi srfi-1) #:hide (partition))
  #:use-module (ice-9 match)
  #:export (destroy-plan
            format-plan
            mount-plan
            unmount-plan
            install-plan
            mode->plan
            %btrfs-scratch-directory))

(define %btrfs-scratch-directory "/tmp/parti-btrfs")

(define (mib n)
  (string-append (number->string n) "MiB"))

(define (parted device . args)
  `(run "parted" "--script" "--align" "optimal" ,device "--" ,@args))

;;;
;;; Partitioning.
;;;

(define (parted-fs-type part)
  "Return the file system hint for 'mkpart', or #f."
  (match (part-content part)
    ((? fs? fs)
     (case (fs-type fs)
       ((efi vfat) "fat32")
       ((ext4) "ext4")
       ((btrfs) "btrfs")
       ((xfs) "xfs")
       ((linux-swap) "linux-swap")
       (else #f)))
    (_ #f)))

(define (part-flags part)
  (case (part-kind part)
    ((efi) '("esp"))
    ((bios-boot) '("bios_grub"))
    ((lvm) '("lvm"))
    (else '())))

(define (partition-steps d)
  (let ((device (ndisk-device d)))
    (append
     (list `(comment ,(format #f "disk ~a: ~a (~a)" (ndisk-name d) device
                              (ndisk-type d)))
           `(run "wipefs" "--all" "--force" ,device)
           (parted device "mklabel" (symbol->string (ndisk-type d))))
     (append-map
      (lambda (part)
        (let ((fs-type (parted-fs-type part))
              (end (match (part-end part)
                     ('rest "100%")
                     (n (mib n)))))
          (cons (apply parted device "mkpart"
                       `(,(or (part-name part) "primary")
                         ,@(if fs-type (list fs-type) '())
                         ,(mib (part-start part))
                         ,end))
                (map (lambda (flag)
                       (parted device "set"
                               (number->string (part-number part)) flag "on"))
                     (part-flags part)))))
      (ndisk-parts d))
     (list `(run "partprobe" ,device)
           '(run "udevadm" "settle")))))

;;;
;;; Destroying.
;;;

(define (destroy-plan layout)
  "Return the plan that tears down whatever currently lives on the disks of
LAYOUT: mounts, swap, LUKS, LVM, RAID and all signatures."
  (cons '(comment "tear down everything currently on the disks")
        (list `(destroy-disks ,@(map ndisk-device (layout-disks layout))))))

;;;
;;; Formatting.
;;;

(define (mkfs fs)
  (let* ((label (fs-label fs))
         (extra (fs-format-options fs))
         (device (fs-device fs)))
    (define (labelled flag)
      (if label (list flag label) '()))
    `(run ,@(case (fs-type fs)
              ((efi vfat) `("mkfs.fat" "-F" "32" ,@(labelled "-n")))
              ((ext4) `("mkfs.ext4" "-F" "-O" "large_dir" ,@(labelled "-L")))
              ((btrfs) `("mkfs.btrfs" "-f" ,@(labelled "-L")))
              ((xfs) `("mkfs.xfs" "-f" ,@(labelled "-L")))
              ((linux-swap) `("mkswap" "-f" ,@(labelled "-L"))))
          ,@extra
          ,device)))

(define (subvolume-steps fs)
  (match (fs-subvolumes fs)
    (() '())
    (subvolumes
     (let ((dir %btrfs-scratch-directory))
       (append
        (list `(run "mkdir" "-p" ,dir)
              `(run "mount" "-t" "btrfs" ,(fs-device fs) ,dir))
        (map (lambda (sv)
               `(run "btrfs" "subvolume" "create"
                     ,(string-append dir "/" (subvolume-name sv))))
             subvolumes)
        (list `(run "umount" ,dir)))))))

(define (luks-open-step luks)
  `(run "cryptsetup" "open" "--type" "luks"
        ,@(match (luks-passphrase-file luks)
            (#f '())
            (file (list "--key-file" file)))
        ,(luks-device luks) ,(luks-name luks)))

(define (format-node node)
  (match node
    ((? bios-boot?) '())
    ((? fs? fs)
     (cons (mkfs fs) (subvolume-steps fs)))
    ((? luks? luks)
     (let ((key-file (luks-passphrase-file luks)))
       (append
        (list `(comment ,(format #f "LUKS volume ~a on ~a" (luks-name luks)
                                 (luks-device luks)))
              `(run "cryptsetup" "--batch-mode" "luksFormat"
                    ,@(luks-format-options luks)
                    "--uuid" ,(luks-uuid luks)
                    ,@(if key-file '() '("--verify-passphrase"))
                    ,(luks-device luks)
                    ,@(if key-file (list key-file) '()))
              (luks-open-step luks))
        (format-node (luks-content luks)))))
    ((? vg? vg)
     (append
      (list `(comment ,(format #f "LVM volume group ~a on ~a" (vg-name vg)
                               (vg-pv-device vg)))
            `(run "pvcreate" "--yes" ,(vg-pv-device vg))
            `(run "vgcreate" ,(vg-name vg) ,(vg-pv-device vg)))
      (map (lambda (lv)
             `(run "lvcreate" "--yes" "--wipesignatures" "y"
                   ,@(match (lv-size lv)
                       ('rest '("--extents" "100%FREE"))
                       (size (list "--size" size)))
                   "--name" ,(lv-name lv) ,(vg-name vg)))
           (vg-volumes vg))
      (append-map (compose format-node lv-content) (vg-volumes vg))))))

(define (format-plan layout)
  "Return the plan that wipes, partitions and formats every disk of LAYOUT.
LUKS volumes stay open and volume groups active, ready for mounting."
  (append-map (lambda (d)
                (append (partition-steps d)
                        (append-map (compose format-node part-content)
                                    (ndisk-parts d))))
              (layout-disks layout)))

;;;
;;; Mounting.
;;;

(define (target root mount-point)
  (let ((root (if (and (> (string-length root) 1) (string-suffix? "/" root))
                  (string-drop-right root 1)
                  root)))
    (cond ((string=? mount-point "/") root)
          ((string=? root "/") mount-point)
          (else (string-append root mount-point)))))

(define* (mount-plan layout #:key (root "/mnt"))
  "Return the plan that opens and mounts everything in LAYOUT under ROOT
and enables swap."
  (let ((opens (open-steps-ordered layout)))
    (append
     (if (null? opens)
         '()
         (cons '(comment "open encrypted volumes and volume groups") opens))
     (list `(comment ,(format #f "mount file systems under ~a" root)))
     (append-map
      (match-lambda
        ((mount-point device type options _)
         (let ((dir (target root mount-point)))
           (list `(run "mkdir" "-p" ,dir)
                 `(unless-ok ("mountpoint" "-q" ,dir)
                             (run "mount" "-t" ,type
                                  ,@(if options (list "-o" options) '())
                                  ,device ,dir))))))
      (mount-entries layout))
     (match (layout-swaps layout)
       (() '())
       (swaps
        (cons '(comment "enable swap")
              (map (lambda (fs) `(try "swapon" ,(fs-device fs))) swaps)))))))

(define (open-steps-ordered layout)
  ;; Keep the order of the tree: a volume group inside a LUKS volume is
  ;; activated after the volume is opened.
  (let ((order (filter (lambda (n) (or (luks? n) (vg? n)))
                       (layout-open-order layout))))
    (map (lambda (node)
           (if (luks? node)
               `(unless-ok ("test" "-e" ,(string-append "/dev/mapper/"
                                                        (luks-name node)))
                           ,(luks-open-step node))
               `(run "vgchange" "--activate" "ay" ,(vg-name node))))
         order)))

(define (layout-open-order layout)
  (define (walk node)
    (cond ((luks? node) (cons node (walk (luks-content node))))
          ((vg? node) (list node))
          (else '())))
  (append-map (lambda (d) (append-map (compose walk part-content)
                                      (ndisk-parts d)))
              (layout-disks layout)))

(define* (unmount-plan layout #:key (root "/mnt"))
  "Return the plan that unmounts ROOT, disables swap, deactivates volume
groups and closes LUKS volumes, inner layers first."
  (append
   ;; After 'install' on the Guix installation image, cow-store has moved an
   ;; overlay onto /gnu/store whose writes go to ROOT, and bind-mounted
   ;; ROOT/tmp on /tmp.  Stopping cow-store leaves both in place (the live
   ;; system keeps using them), so ROOT stays busy until reboot.
   (list `(fail-if ("findmnt" "--noheadings" "--output" "TARGET"
                    "--types" "overlay" "--mountpoint" "/gnu/store")
                   "cow-store is active: the store and /tmp of the live system \
live on the target until reboot, so it cannot be unmounted now; reboot \
instead"))
   (map (lambda (fs) `(try "swapoff" ,(fs-device fs))) (layout-swaps layout))
   (list `(if-ok ("mountpoint" "-q" ,root)
                 (run "umount" "--recursive" ,root)))
   (map (lambda (node)
          (if (vg? node)
              ;; Once the LUKS volume below is closed, the volume group is
              ;; gone and vgchange would fail; parti creates all logical
              ;; volumes together, so the first one stands for the group.
              `(if-ok ("test" "-e" ,(string-append
                                     "/dev/mapper/"
                                     (lv-dm-name (first (vg-volumes node)))))
                      (run "vgchange" "--activate" "n" ,(vg-name node)))
              `(if-ok ("test" "-e" ,(string-append "/dev/mapper/"
                                                   (luks-name node)))
                      (run "cryptsetup" "close" ,(luks-name node)))))
        (reverse (layout-open-order layout)))))

(define* (install-plan layout config #:key (root "/mnt") (load-path '())
                       (disk-file #f))
  "Return the plan that destroys, formats and mounts LAYOUT, copies CONFIG
and DISK-FILE to ROOT/etc/, then runs 'guix system init' on that copy of
CONFIG, passing each directory of LOAD-PATH as '-L'."
  (let* ((etc (target root "/etc"))
         (installed-config (string-append etc "/" (basename config))))
    (when (and disk-file (string=? (basename disk-file) (basename config)))
      (disko-error "the disk file and the configuration file must have \
different names (both are copied to ~a)" etc))
    (append (destroy-plan layout)
            (format-plan layout)
            (mount-plan layout #:root root)
            (list '(comment "install Guix System")
                  ;; The copies under ROOT/etc are what 'guix system
                  ;; reconfigure' uses later.  Copy before cow-store: it
                  ;; bind-mounts ROOT/tmp over /tmp, hiding files there.
                  `(run "mkdir" "-p" ,etc)
                  `(run "cp" ,config ,installed-config))
            (if disk-file
                (list `(run "cp" ,disk-file
                            ,(string-append etc "/" (basename disk-file))))
                '())
            (list
             ;; On the Guix installation image, store writes must go to the
             ;; target disk instead of the RAM-backed live store.
             `(if-ok ("herd" "status" "cow-store")
                     (run "herd" "start" "cow-store" ,root))
             `(run "guix" "system" "init"
                   ,@(append-map (lambda (dir) (list "-L" dir)) load-path)
                   ,installed-config ,root)))))

(define* (mode->plan mode layout #:key (root "/mnt"))
  "Return the plan for MODE, a list of symbols among destroy, format, mount
and unmount, in the given order."
  (append-map (lambda (m)
                (case m
                  ((destroy) (destroy-plan layout))
                  ((format) (format-plan layout))
                  ((mount) (mount-plan layout #:root root))
                  ((unmount) (unmount-plan layout #:root root))
                  (else (disko-error "unknown mode '~a' (use destroy, format, \
mount, unmount)" m))))
              mode))
