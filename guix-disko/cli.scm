;;; guix-disko --- declarative disk layouts for GNU Guix System
;;; SPDX-License-Identifier: MIT
;;;
;;; Command-line interface.  'main' takes the runner as an argument so the
;;; whole command line can be exercised in tests without touching disks.

(define-module (guix-disko cli)
  #:use-module (guix-disko dsl)
  #:use-module (guix-disko layout)
  #:use-module (guix-disko plan)
  #:use-module (guix-disko steps)
  #:use-module (guix-disko os-config)
  #:use-module ((srfi srfi-1) #:hide (partition))
  #:use-module (ice-9 getopt-long)
  #:use-module (ice-9 match)
  #:export (main
            %version))

(define %version "0.1.0")

(define %usage "\
Usage: guix-disko COMMAND [OPTION...] DISK-FILE [CONFIG-FILE]

Declarative disk partitioning for GNU Guix System.  DISK-FILE is a Scheme
file that evaluates to a (disk ...) or a list of them.

Commands:
  render      print the shell steps for --mode (default: format); runs nothing
  format      wipe, partition and format the disks (needs --yes)
  mount       open LUKS volumes, activate LVM, mount under --root, enable swap
  unmount     undo 'mount'
  os-config   print the operating-system fields (bootloader, mapped-devices,
              file-systems, swap-devices) that match DISK-FILE
  install     format, mount, then 'guix system init CONFIG-FILE ROOT'
              (needs --yes)

Options:
  -m, --mode=MODES   for render: comma-separated list of format, mount,
                     unmount (e.g. format,mount)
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
    (yes (single-char #\y) (value #f))
    (help (single-char #\h) (value #f))
    (load-path (single-char #\L) (value #t))
    (version (single-char #\V) (value #f))))

(define (parse-mode str)
  (map string->symbol (string-split str #\,)))

(define (destructive-refusal layout command out)
  (format out "guix-disko: '~a' wipes all data on:~%" command)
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
         (format out "guix-disko ~a~%" %version)
         0)
        ((command . rest)
         (let* ((opts (getopt-long (cons "guix-disko" rest) %options))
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
             (format out "guix-disko ~a~%" %version) 0)
            (else
             (match command
               ("render"
                (let ((layout (read-disks (one-file))))
                  (render-plan (mode->plan (parse-mode
                                            (option-ref opts 'mode "format"))
                                           layout #:root root)
                               #:port out)
                  0))
               ("format"
                (let ((layout (read-disks (one-file))))
                  (cond ((and (not yes?) (not dry-run?))
                         (destructive-refusal layout command err))
                        (else
                         (unless dry-run? (check-block-devices layout runner))
                         (execute (format-plan layout))))))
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
                              #:load-path
                              (filter-map (match-lambda
                                            (('load-path . dir) dir)
                                            (_ #f))
                                          opts)))))))
                  (_ (disko-error "'install' takes DISK-FILE and CONFIG-FILE"))))
               (_
                (disko-error "unknown command '~a'; see 'guix-disko --help'"
                             command)))))))))
    (lambda (key . args)
      (match (cons key args)
        (('disko-error message)
         (format err "guix-disko: error: ~a~%" message)
         1)
        (('quit status) (if (integer? status) status 1))
        (('misc-error _ fmt fmt-args _)
         (format err "guix-disko: error: ~a~%" (apply format #f fmt fmt-args))
         1)
        (_
         (display "guix-disko: error: " err)
         (print-exception err #f key args)
         1)))))
