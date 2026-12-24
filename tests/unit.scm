;;; Unit tests; run with: guile --no-auto-compile -L modules tests/unit.scm
;;; SPDX-License-Identifier: MIT

(use-modules (parti dsl)
             (parti layout)
             (parti plan)
             (parti steps)
             (parti os-config)
             (parti cli)
             ((srfi srfi-1) #:hide (partition))
             (srfi srfi-11)
             (srfi srfi-64)
             (ice-9 match)
             (ice-9 regex))

(define (error-message thunk)
  "Return the disko-error message raised by THUNK, or #f."
  (catch 'disko-error
    (lambda () (thunk) #f)
    (lambda (key message) message)))

(define-syntax-rule (test-disko-error name rx body ...)
  (test-assert name
    (let ((message (error-message (lambda () body ...))))
      (and message (string-match rx message)))))

(define (simple-disk . partitions)
  (disk (name "d") (device "/dev/sda") (partitions partitions)))

(define (all-commands plan)
  "The commands of PLAN, including guarded ones, as argument lists."
  (append-map (match-lambda
                (('comment _) '())
                (('run argv ...) (list argv))
                (('try argv ...) (list argv))
                (('fail-if test _) (list test))
                (((or 'unless-ok 'if-ok) test inner)
                 (all-commands (list inner))))
              plan))

(test-begin "parti")

;;; DSL records

(test-group "dsl"
  (test-equal "defaults are filled in"
    'gpt
    (disk-type (disk (device "/dev/sda"))))
  (test-equal "default LUKS options use PBKDF2 for GRUB"
    '("--type" "luks2" "--pbkdf" "pbkdf2")
    (partition-luks-format-options (partition (size "1G") (type 'luks))))
  (test-disko-error "unknown field" "unknown field 'mountpoint'"
    (partition (size "1G") (type 'ext4) (mountpoint "/")))
  (test-disko-error "missing required field" "missing required field 'device'"
    (disk (type 'gpt)))
  (test-disko-error "field given twice" "given twice"
    (partition (size "1G") (size "2G") (type 'ext4))))

;;; Helpers

(test-group "helpers"
  (test-equal "sd partition" "/dev/sda2" (partition-device-name "/dev/sda" 2))
  (test-equal "nvme partition" "/dev/nvme0n1p1"
    (partition-device-name "/dev/nvme0n1" 1))
  (test-equal "mmc partition" "/dev/mmcblk0p3"
    (partition-device-name "/dev/mmcblk0" 3))
  (test-equal "by-id partition" "/dev/disk/by-id/ata-X-part1"
    (partition-device-name "/dev/disk/by-id/ata-X" 1))
  (test-equal "MiB" 512 (parse-size "512M"))
  (test-equal "GiB" 20480 (parse-size "20G"))
  (test-equal "GiB long" 1024 (parse-size "1GiB"))
  (test-equal "TiB" (* 2 1024 1024) (parse-size "2T"))
  (test-eq "rest" 'rest (parse-size 'rest))
  (test-eq "100%" 'rest (parse-size "100%"))
  (test-disko-error "bad size" "invalid size" (parse-size "12 GB"))
  (test-disko-error "zero size" "must not be zero" (parse-size "0M"))
  (test-equal "uuid is deterministic"
    (derive-uuid "/dev/sda:cryptroot") (derive-uuid "/dev/sda:cryptroot"))
  (test-assert "uuids differ"
    (not (string=? (derive-uuid "/dev/sda:a") (derive-uuid "/dev/sda:b"))))
  (test-assert "uuid shape"
    (string-match "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"
                  (derive-uuid "x")))
  (test-equal "quote plain" "/dev/sda1" (shell-quote "/dev/sda1"))
  (test-equal "quote space" "'my disk'" (shell-quote "my disk"))
  (test-equal "quote quote" "'it'\\''s'" (shell-quote "it's"))
  (test-equal "quote empty" "''" (shell-quote "")))

;;; Validation

(test-group "validation"
  (test-disko-error "only last partition may use rest" "only the last partition"
    (disks->layout (simple-disk (partition (label "a") (size 'rest) (type 'ext4))
                                (partition (label "b") (size "1G") (type 'ext4)))))
  (test-disko-error "unknown partition type" "unknown partition type 'zfs'"
    (disks->layout (simple-disk (partition (size "1G") (type 'zfs)))))
  (test-disko-error "plain file system needs a label" "needs a label"
    (disks->layout (simple-disk (partition (size "1G") (type 'ext4)
                                           (mount-point "/")))))
  (test-disko-error "ext4 label length" "longer than 16"
    (disks->layout (simple-disk (partition (label "a-very-long-label-x")
                                           (size "1G") (type 'ext4)))))
  (test-disko-error "vfat label length" "longer than 11"
    (disks->layout (simple-disk (partition (label "EFISYSTEMPART")
                                           (size "1G") (type 'efi)))))
  (test-disko-error "relative mount point" "absolute"
    (disks->layout (simple-disk (partition (label "r") (size "1G") (type 'ext4)
                                           (mount-point "mnt")))))
  (test-disko-error "duplicate mount point" "mount point \"/\" is used more"
    (disks->layout (simple-disk
                    (partition (label "a") (size "1G") (type 'ext4) (mount-point "/"))
                    (partition (label "b") (size "1G") (type 'ext4) (mount-point "/")))))
  (test-disko-error "duplicate label" "label \"a\" is used more"
    (disks->layout (simple-disk
                    (partition (label "a") (size "1G") (type 'ext4))
                    (partition (label "a") (size "1G") (type 'ext4)))))
  (test-disko-error "subvolumes need btrfs" "subvolumes need a btrfs"
    (disks->layout (simple-disk
                    (partition (label "a") (size "1G") (type 'ext4)
                               (subvolumes (list (subvolume (name "@")
                                                            (mount-point "/"))))))))
  (test-disko-error "luks needs content" "needs a content field"
    (disks->layout (simple-disk (partition (label "c") (size "1G") (type 'luks)))))
  (test-disko-error "lvm needs lvm-group" "must be an \\(lvm-group"
    (disks->layout (simple-disk (partition (label "c") (size "1G") (type 'lvm)))))
  (test-disko-error "EFI cannot be encrypted" "cannot be encrypted"
    (disks->layout (simple-disk (partition (size "1G") (type 'efi)
                                           (encrypted #t)))))
  (test-disko-error "encrypted needs a name" "needs a luks-name or a label"
    (disks->layout (simple-disk (partition (size "1G") (type 'ext4)
                                           (encrypted #t)))))
  (test-disko-error "msdos has 4 primaries" "at most 4"
    (disks->layout (disk (device "/dev/sda") (type 'msdos)
                         (partitions
                          (map (lambda (i)
                                 (partition (label (string-append "p" (number->string i)))
                                            (size "1G") (type 'ext4)))
                               (iota 5))))))
  (test-disko-error "bios-boot needs gpt" "for GPT disks"
    (disks->layout (disk (device "/dev/sda") (type 'msdos)
                         (partitions (list (partition (size "1M") (type 'bios-boot)))))))
  (test-disko-error "not a disk" "expected a \\(disk"
    (disks->layout (list 42)))
  (test-disko-error "swap has no mount point" "swap has no mount point"
    (disks->layout (simple-disk (partition (label "s") (size "1G")
                                           (type 'linux-swap) (mount-point "/swap")))))
  (test-disko-error "bad subvolume name" "subvolume name"
    (disks->layout (simple-disk
                    (partition (label "r") (size "1G") (type 'btrfs)
                               (subvolumes (list (subvolume (name "../x")))))))))

;;; Layout

(test-group "layout"
  (let* ((layout (disks->layout
                  (disk (device "/dev/nvme0n1")
                        (partitions
                         (list (partition (size "512M") (type 'efi))
                               (partition (label "root") (size 'rest) (type 'btrfs)
                                          (encrypted #t)
                                          (subvolumes
                                           (list (subvolume (name "@home")
                                                            (mount-point "/home"))
                                                 (subvolume (name "@")
                                                            (mount-point "/"))))))))))
         (d (first (layout-disks layout)))
         (parts (ndisk-parts d)))
    (test-equal "disk name defaults to the device basename" "nvme0n1" (ndisk-name d))
    (test-equal "offsets" '((1 . 513) (513 . rest))
      (map (lambda (p) (cons (part-start p) (part-end p))) parts))
    (test-equal "ESP gets default label and mount point" '("ESP" "/boot/efi")
      (let ((fs (part-content (first parts))))
        (list (fs-label fs) (fs-mount-point fs))))
    (test-equal "encrypted shorthand names the LUKS volume" "cryptroot"
      (luks-name (part-content (second parts))))
    (test-equal "mounts are sorted parents first" '("/" "/home" "/boot/efi")
      (map car (mount-entries layout)))
    (test-equal "subvolume mount options" "subvol=@"
      (fourth (first (mount-entries layout))))))

(test-group "guix mount options"
  (let-values (((flags data fields)
                (split-mount-options '("noatime" "subvol=@home" "rw" "nodev"
                                       "compress=zstd" "noatime" "nofail" "ro"))))
    (test-equal "generic options become flags, once each"
      '(no-atime no-dev read-only) flags)
    (test-equal "file system options stay options" '("subvol=@home" "compress=zstd") data)
    (test-equal "nofail becomes mount-may-fail?" '((mount-may-fail? #t)) fields))
  (test-disko-error "unsupported generic option" "cannot be expressed"
    (split-mount-options '("sync")))
  (test-disko-error "validated with the disk file" "/data: mount option \"user\""
    (disks->layout (simple-disk (partition (label "d") (size "1G") (type 'ext4)
                                           (mount-point "/data")
                                           (mount-options '("user"))))))
  (test-equal "os-config splits flags and options"
    '(file-system (mount-point "/home") (device "/dev/mapper/cryptroot")
                  (type "btrfs") (flags '(no-atime))
                  (options "subvol=@home,compress=zstd")
                  (dependencies mapped-devices))
    (find (lambda (fs) (equal? (cadr fs) '(mount-point "/home")))
          (file-system-sexps (read-disks "examples/luks-btrfs.scm"))))
  (test-equal "noauto"
    '((mount? #f))
    (let-values (((f d fields) (split-mount-options '("noauto")))) fields)))

;;; Plans

(test-group "plans"
  (let* ((layout (read-disks "examples/lvm-on-luks.scm"))
         (format-commands (all-commands (format-plan layout))))
    (test-assert "format starts by wiping the disk"
      (equal? '("wipefs" "--all" "--force" "/dev/sda") (first format-commands)))
    (test-assert "luksFormat gets the derived UUID"
      (any (lambda (argv)
             (and (member "luksFormat" argv)
                  (member (luks-uuid (first (layout-luks-volumes layout))) argv)))
           format-commands))
    (test-assert "the volume group sits on the LUKS mapping"
      (member '("vgcreate" "vg0" "/dev/mapper/cryptsystem") format-commands))
    (test-assert "last logical volume takes the rest"
      (member '("lvcreate" "--yes" "--wipesignatures" "y" "--extents" "100%FREE"
                "--name" "home" "vg0")
              format-commands))
    (test-equal "mount opens LUKS before activating LVM"
      '("cryptsetup" "vgchange")
      (filter-map (lambda (argv)
                    (and (member (car argv) '("cryptsetup" "vgchange")) (car argv)))
                  (all-commands (mount-plan layout))))
    (test-equal "unmount deactivates LVM before closing LUKS"
      '("vgchange" "cryptsetup")
      (filter-map (lambda (argv)
                    (and (member (car argv) '("cryptsetup" "vgchange")) (car argv)))
                  (all-commands (unmount-plan layout))))
    (test-assert "mount honors --root"
      (member '("mount" "-t" "ext4" "/dev/mapper/vg0-home" "/target/home")
              (all-commands (mount-plan layout #:root "/target/"))))))

;;; Execution with a mock runner

(test-group "execution"
  (let-values (((runner recorded) (make-recording-runner)))
    (execute-plan '((comment "x")
                    (run "true" "1")
                    (unless-ok ("test" "-e" "/dev/mapper/x") (run "open" "x"))
                    (if-ok ("probe") (run "after-probe")))
                  #:runner runner #:log (%make-void-port "w"))
    (test-equal "guards consult the runner; succeeding test skips unless-ok"
      '(("true" "1") ("test" "-e" "/dev/mapper/x") ("probe") ("after-probe"))
      (recorded)))
  (let-values (((runner recorded)
                (make-recording-runner (lambda (argv)
                                         (if (equal? argv '("fail")) 3 0)))))
    (test-disko-error "a failing command stops the plan" "exit status 3: fail"
      (execute-plan '((run "ok") (run "fail") (run "never"))
                    #:runner runner #:log (%make-void-port "w")))
    (test-equal "nothing runs after the failure" '(("ok") ("fail")) (recorded)))
  (let-values (((runner recorded) (make-recording-runner)))
    (test-disko-error "fail-if stops when its test succeeds" "^cow-store"
      (execute-plan '((fail-if ("findmnt" "x") "cow-store is active") (run "never"))
                    #:runner runner #:log (%make-void-port "w")))
    (test-equal "and runs nothing after it" '(("findmnt" "x")) (recorded)))
  (let-values (((runner recorded)
                (make-recording-runner (lambda (argv)
                                         (if (equal? (car argv) "findmnt") 1 0)))))
    (execute-plan '((fail-if ("findmnt" "x") "no") (run "next"))
                  #:runner runner #:log (%make-void-port "w"))
    (test-equal "fail-if goes on when its test fails" '(("findmnt" "x") ("next"))
      (recorded)))
  (let-values (((runner recorded) (make-recording-runner (const 1))))
    (execute-plan '((try "swapon" "/dev/x")) #:runner runner
                  #:log (%make-void-port "w"))
    (test-equal "try ignores failure" '(("swapon" "/dev/x")) (recorded))))

;;; Command line

(define (run-cli args . responses)
  "Run the CLI with a recording runner; return (STATUS STDOUT STDERR COMMANDS)."
  (let-values (((runner recorded) (apply make-recording-runner responses)))
    (let* ((err (open-output-string))
           (out (open-output-string))
           (status (main args #:runner runner #:out out #:err err)))
      (list status (get-output-string out) (get-output-string err) (recorded)))))

(test-group "cli"
  (match (run-cli '("format" "examples/bios-ext4.scm"))
    ((status out err commands)
     (test-equal "format without --yes refuses" 2 status)
     (test-assert "and names the disk" (string-contains err "/dev/vda"))
     (test-equal "and runs nothing" '() commands)))
  (match (run-cli '("install" "examples/bios-ext4.scm" "examples/bios-ext4.scm"))
    ((status _ _ commands)
     (test-equal "install without --yes refuses" 2 status)
     (test-equal "and runs nothing" '() commands)))
  (match (run-cli '("format" "--dry-run" "examples/bios-ext4.scm"))
    ((status out _ commands)
     (test-equal "dry run succeeds" 0 status)
     (test-assert "dry run prints the steps" (string-contains out "mkfs.ext4"))
     (test-equal "dry run runs nothing" '() commands)))
  (match (run-cli '("format" "--yes" "examples/bios-ext4.scm"))
    ((status _ _ commands)
     (test-equal "format --yes succeeds" 0 status)
     (test-equal "checks the block device first" '("test" "-b" "/dev/vda")
       (first commands))
     (test-equal "then runs the format plan"
       (all-commands (format-plan (read-disks "examples/bios-ext4.scm")))
       (cdr commands))))
  (match (run-cli '("format" "--yes" "examples/bios-ext4.scm")
                  (lambda (argv) (if (equal? (car argv) "test") 1 0)))
    ((status _ err commands)
     (test-equal "missing block device fails" 1 status)
     (test-assert "with a message" (string-contains err "not a block device"))
     (test-equal "before anything else runs" 1 (length commands))))
  ;; Nothing is open or mounted yet: the 'test -e' and 'mountpoint' guards fail.
  (match (run-cli '("mount" "--root" "/target" "examples/luks-btrfs.scm")
                  (lambda (argv)
                    (if (member (car argv) '("test" "mountpoint")) 1 0)))
    ((status _ _ commands)
     (test-equal "mount succeeds" 0 status)
     (test-assert "opens the LUKS volume"
       (member '("cryptsetup" "open" "--type" "luks" "/dev/nvme0n1p3" "cryptroot")
               commands))
     (test-assert "mounts the root subvolume under --root"
       (member '("mount" "-t" "btrfs" "-o" "subvol=@root,compress=zstd"
                 "/dev/mapper/cryptroot" "/target")
               commands))))
  (match (run-cli '("destroy" "examples/two-disks.scm"))
    ((status _ err commands)
     (test-equal "destroy without --yes refuses" 2 status)
     (test-assert "and names both disks"
       (and (string-contains err "/dev/sdb")
            (string-contains err "/dev/disk/by-id/nvme-EXAMPLE_SYSTEM")))
     (test-equal "and runs nothing" '() commands)))
  (match (run-cli '("destroy" "--yes" "examples/two-disks.scm"))
    ((status _ _ commands)
     (test-equal "destroy --yes succeeds" 0 status)
     (test-equal "checks block devices, then destroys each disk"
       (list '("test" "-b" "/dev/disk/by-id/nvme-EXAMPLE_SYSTEM")
             '("test" "-b" "/dev/sdb")
             (destroy-disks-argv '("/dev/disk/by-id/nvme-EXAMPLE_SYSTEM"
                                   "/dev/sdb")))
       commands)))
  (match (run-cli '("destroy" "--yes" "examples/bios-ext4.scm")
                  (lambda (argv) (if (equal? (car argv) "sh") 1 0)))
    ((status _ err _)
     (test-equal "failing destroy fails" 1 status)
     (test-assert "with a message" (string-contains err "destroying /dev/vda failed"))))
  (match (run-cli '("format" "--yes" "--destroy" "examples/bios-ext4.scm"))
    ((status _ _ commands)
     (test-equal "format --destroy succeeds" 0 status)
     (test-equal "destroys before partitioning"
       (list (destroy-disks-argv '("/dev/vda")) '("wipefs" "--all" "--force" "/dev/vda"))
       (list (second commands) (third commands)))))
  (match (run-cli '("run" "--mode" "mount" "examples/bios-ext4.scm"))
    ((status _ _ commands)
     (test-equal "run --mode mount needs no --yes" 0 status)
     (test-assert "and does not check block devices"
       (not (member '("test" "-b" "/dev/vda") commands)))))
  (match (run-cli '("run" "--mode" "destroy,format,mount" "examples/bios-ext4.scm"))
    ((status _ _ commands)
     (test-equal "run with destroy needs --yes" 2 status)
     (test-equal "and runs nothing" '() commands)))
  (match (run-cli '("run" "examples/bios-ext4.scm"))
    ((status _ err _)
     (test-equal "run without --mode" 1 status)
     (test-assert "says so" (string-contains err "needs --mode"))))
  (match (run-cli '("render" "--mode" "destroy" "examples/bios-ext4.scm"))
    ((status out _ commands)
     (test-equal "render destroy" 0 status)
     (test-assert "defines and calls the function"
       (and (string-contains out "parti_destroy() {")
            (string-contains out "parti_destroy /dev/vda")))
     (test-equal "runs nothing" '() commands)))
  (match (run-cli '("install" "--yes" "--dry-run" "examples/bios-ext4.scm"
                    "config.scm"))
    ((status out _ commands)
     (test-equal "install dry run succeeds" 0 status)
     (test-assert "destroys first"
       (< (string-contains out "parti_destroy /dev/vda")
          (string-contains out "parted")))
     (test-assert "ends with guix system init"
       (string-contains out "guix system init /mnt/etc/config.scm /mnt"))
     (test-assert "copies config and disk file to the target before cow-store"
       (let ((cp (string-contains out "cp config.scm /mnt/etc/config.scm"))
             (cp-disk (string-contains out "cp examples/bios-ext4.scm /mnt/etc/bios-ext4.scm"))
             (cow (string-contains out "herd start cow-store")))
         (and cp cp-disk cow (< cp cow) (< cp-disk cow))))
     (test-equal "and runs nothing" '() commands)))
  (match (run-cli '("install" "--yes" "--dry-run" "-L" "/src/parti"
                    "examples/bios-ext4.scm" "config.scm"))
    ((status out _ _)
     (test-assert "install passes -L to guix system init"
       (string-contains out "guix system init -L /src/parti /mnt/etc/config.scm /mnt"))))
  (match (run-cli '("install" "--yes" "--dry-run" "examples/bios-ext4.scm"
                    "other/bios-ext4.scm"))
    ((status _ err _)
     (test-equal "install refuses config and disk file with the same name" 1 status)
     (test-assert "says so" (string-contains err "different names"))))
  (match (run-cli '("os-config" "examples/bios-ext4.scm"))
    ((status out _ _)
     (test-equal "os-config succeeds" 0 status)
     (test-assert "prints file-systems" (string-contains out "(file-systems"))))
  (match (run-cli '("frobnicate" "examples/bios-ext4.scm"))
    ((status _ err commands)
     (test-equal "unknown command" 1 status)
     (test-assert "says so" (string-contains err "unknown command"))
     (test-equal "runs nothing" '() commands)))
  (match (run-cli '("render" "no-such-file.scm"))
    ((status _ err _)
     (test-equal "missing file" 1 status)
     (test-assert "says so" (string-contains err "no such file")))))

(define failures (test-runner-fail-count (test-runner-current)))
(test-end "parti")
(exit (zero? failures))
