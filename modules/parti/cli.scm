;;; parti --- declarative disk layouts for GNU Guix System
;;; SPDX-License-Identifier: MIT
;;;
;;; Command-line interface.  'main' takes the runner as an argument so the
;;; whole command line can be exercised in tests without touching disks.

(define-module (parti cli)
  #:use-module (parti dsl)
  #:use-module (parti layout)
  #:use-module (parti plan)
  #:use-module (parti steps)
  #:use-module (parti os-config)
  #:use-module ((srfi srfi-1) #:hide (partition))
  #:use-module (ice-9 getopt-long)
  #:use-module (ice-9 match)
  #:export (main
            %version))

(define %version "0.1.0")

(define %usage "\
Usage: parti COMMAND [OPTION...] DISK-FILE [CONFIG-FILE]

Declarative disk partitioning for GNU Guix System.  DISK-FILE is a Scheme
file that evaluates to a (disk ...) or a list of them.

Commands:
  render      print the shell steps for --mode (default: format); runs nothing
  destroy     tear down what is on the disks now: unmount, swapoff, close
              LUKS, remove LVM, stop RAID, wipe all signatures (needs --yes)
  format      partition and format the disks (needs --yes); with --destroy,
              run 'destroy' first
  run         run --mode, e.g. --mode=destroy,format,mount (needs --yes when
              the mode includes destroy or format)
  mount       open LUKS volumes, activate LVM, mount under --root, enable swap
  unmount     undo 'mount'
  os-config   print the operating-system fields (bootloader, mapped-devices,
              file-systems, swap-devices) that match DISK-FILE
  install     destroy, format, mount, copy CONFIG-FILE and DISK-FILE to
              ROOT/etc/, then 'guix system init ROOT/etc/CONFIG-FILE ROOT'
              (needs --yes)

Options:
  -m, --mode=MODES   for render and run: comma-separated list of destroy,
                     format, mount, unmount (e.g. destroy,format,mount)
  -d, --destroy      for format: run 'destroy' first
  -r, --root=DIR     target root directory (default: /mnt)
  -n, --dry-run      print what would be run instead of running it
  -y, --yes          confirm that every disk in DISK-FILE may be wiped
  -L, --load-path=DIR  for install: pass '-L DIR' to 'guix system init'
                     (may be repeated)
  -h, --help         show this help
  -V, --version      show the version
")

(define %options
  '((mode (single-char #\m) (value #t))
    (root (single-char #\r) (value #t))
    (dry-run (single-char #\n) (value #f))
    (destroy (single-char #\d) (value #f))
    (yes (single-char #\y) (value #f))
    (help (single-char #\h) (value #f))
    (load-path (single-char #\L) (value #t))
    (version (single-char #\V) (value #f))))

(define (parse-mode str)
  (map string->symbol (string-split str #\,)))

(define (destructive-refusal layout command out)
  (format out "parti: '~a' wipes all data on:~%" command)
  (for-each (lambda (d) (format out "  ~a (~a)~%" (ndisk-device d) (ndisk-name d)))
            (layout-disks layout))
  (format out "Pass --yes to proceed, or --dry-run to see the steps.~%")
  2)

(define* (check-block-devices layout runner)
  (for-each (lambda (d)
              (unless (zero? (runner (list "test" "-b" (ndisk-device d))))
                (disko-error "~a is not a block device" (ndisk-device d))))
            (layout-disks layout)))

(define* (main args #:key (runner system-runner)
               (out (current-output-port))
               (err (current-error-port)))
  "Run the command line ARGS (without the program name) and return the exit
status."
  (catch #t
    (lambda ()
      (match args
        ((or () ("help") ("-h") ("--help"))
         (display %usage out)
         (if (null? args) 2 0))
        (((or "-V" "--version") . _)
         (format out "parti ~a~%" %version)
         0)
        ((command . rest)
         (let* ((opts (getopt-long (cons "parti" rest) %options))
                (files (option-ref opts '() '()))
                (root (option-ref opts 'root "/mnt"))
                (dry-run? (option-ref opts 'dry-run #f))
                (yes? (option-ref opts 'yes #f)))
           (define (one-file)
             (match files
               ((file) file)
               (_ (disko-error "'~a' takes exactly one DISK-FILE" command))))
           (define (execute plan)
             (if dry-run?
                 (render-plan plan #:port out)
                 (execute-plan plan #:runner runner #:log err))
             0)
           (cond
            ((option-ref opts 'help #f) (display %usage out) 0)
            ((option-ref opts 'version #f)
             (format out "parti ~a~%" %version) 0)
            (else
             (match command
               ("render"
                (let ((layout (read-disks (one-file))))
                  (render-plan (mode->plan (parse-mode
                                            (option-ref opts 'mode "format"))
                                           layout #:root root)
                               #:port out)
                  0))
               ((or "destroy" "format" "run")
                (let* ((layout (read-disks (one-file)))
                       (mode (match command
                               ("destroy" '(destroy))
                               ("format" (if (option-ref opts 'destroy #f)
                                             '(destroy format)
                                             '(format)))
                               ("run" (parse-mode
                                       (or (option-ref opts 'mode #f)
                                           (disko-error "'run' needs --mode")))))))
                  (cond ((and (or (memq 'destroy mode) (memq 'format mode))
                              (not yes?) (not dry-run?))
                         (destructive-refusal layout command err))
                        (else
                         (let ((plan (mode->plan mode layout #:root root)))
                           (unless (or dry-run?
                                       (not (or (memq 'destroy mode)
                                                (memq 'format mode))))
                             (check-block-devices layout runner))
                           (execute plan))))))
               ("mount"
                (execute (mount-plan (read-disks (one-file)) #:root root)))
               ("unmount"
                (execute (unmount-plan (read-disks (one-file)) #:root root)))
               ("os-config"
                (let ((file (one-file)))
                  (write-os-config (read-disks file) #:port out #:source file)
                  0))
               ("install"
                (match files
                  ((disk-file config)
                   (let ((layout (read-disks disk-file)))
                     (cond ((and (not yes?) (not dry-run?))
                            (destructive-refusal layout command err))
                           (else
                            (unless dry-run?
                              (unless (file-exists? config)
                                (disko-error "~a: no such file" config))
                              (check-block-devices layout runner))
                            (execute
                             (install-plan
                              layout config #:root root
                              #:disk-file disk-file
                              #:load-path
                              (filter-map (match-lambda
                                            (('load-path . dir) dir)
                                            (_ #f))
                                          opts)))))))
                  (_ (disko-error "'install' takes DISK-FILE and CONFIG-FILE"))))
               (_
                (disko-error "unknown command '~a'; see 'parti --help'"
                             command)))))))))
    (lambda (key . args)
      (match (cons key args)
        (('disko-error message)
         (format err "parti: error: ~a~%" message)
         1)
        (('quit status) (if (integer? status) status 1))
        (('misc-error _ fmt fmt-args _)
         (format err "parti: error: ~a~%" (apply format #f fmt fmt-args))
         1)
        (_
         (display "parti: error: " err)
         (print-exception err #f key args)
         1)))))
