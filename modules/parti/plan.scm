;;; parti --- declarative disk layouts for GNU Guix System
;;; SPDX-License-Identifier: MIT
;;;
;;; A plan is a list of steps.  It can be rendered as a POSIX shell script or
;;; executed through a runner, a procedure that takes an argument list
;;; ("cmd" "arg" ...) and returns its exit status.  Tests pass a mock runner.
;;;
;;; Steps:
;;;   (comment TEXT)
;;;   (run CMD ARG ...)
;;;   (unless-ok (CMD ARG ...) STEP)   run STEP only when the test fails
;;;   (if-ok (CMD ARG ...) STEP)       run STEP only when the test succeeds
;;;   (try CMD ARG ...)                run, ignoring failure
;;;   (fail-if (CMD ARG ...) MESSAGE)  stop with MESSAGE when the test succeeds
;;;   (destroy-disks DEVICE ...)       tear down whatever is on the DEVICEs
;;;                                    now (see %destroy-function)

(define-module (parti plan)
  #:use-module (parti dsl)
  #:use-module (srfi srfi-1)
  #:use-module (ice-9 match)
  #:use-module (ice-9 regex)
  #:export (shell-quote
            step->shell
            render-plan
            execute-plan
            system-runner
            make-recording-runner
            %destroy-function
            destroy-disks-argv))

(define safe-rx (make-regexp "^[A-Za-z0-9_@%+=:,./-]+$"))

(define (shell-quote str)
  "Quote STR for a POSIX shell."
  (if (regexp-exec safe-rx str)
      str
      (string-append "'"
                     (regexp-substitute/global #f "'" str 'pre "'\\''" 'post)
                     "'")))

(define (argv->shell argv)
  (string-join (map shell-quote argv) " "))

;; Shell function behind the 'destroy-disks' step.  Unlike the other steps it
;; looks at the current state of the disk instead of the disk description:
;; it unmounts every file system on the disk or on anything stacked on it
;; (deepest first), disables swap, then, children first, closes LUKS
;; mappings, removes LVM and other device-mapper devices, stops md RAID
;; arrays, and wipes the signatures of every partition and of the disk.
;; It refuses to touch a disk that holds the running root file system.
(define %destroy-function "\
parti_destroy() {
  # All disks at once: a file system on one disk can be mounted below a
  # mount point on another.  Reversing lsblk's tree output and keeping the
  # first occurrence of each name puts every device before its parents,
  # also for devices with several parents (RAID, LVM across disks).
  devices=$(lsblk --noheadings --raw --paths --output NAME \"$@\")
  children_first=$(printf '%s\\n' \"$devices\" | sed -n '1!G;h;$p' | awk '!seen[$0]++')
  mounts=$(for dev in $children_first; do
             findmnt --noheadings --list --output TARGET --source \"$dev\" || true
           done | sort -r -u)
  if printf '%s\\n' \"$mounts\" | grep -qxF /; then
    echo \"parti: refusing to destroy $*: they hold the running root file system\" >&2
    return 1
  fi
  printf '%s\\n' \"$mounts\" | while IFS= read -r target; do
    if [ -n \"$target\" ]; then umount \"$target\"; fi
  done
  swaps=$(swapon --noheadings --raw --show=NAME || true)
  if [ -n \"$swaps\" ]; then
    for dev in $children_first; do
      real=$(readlink -f \"$dev\" 2>/dev/null || echo \"$dev\")
      if printf '%s\\n' \"$swaps\" | grep -qxF -e \"$dev\" -e \"$real\"; then
        swapoff \"$dev\"
      fi
    done
  fi
  for dev in $children_first; do
    type=$(lsblk --noheadings --nodeps --raw --output TYPE \"$dev\" 2>/dev/null) || continue
    case $type in
      crypt) cryptsetup close \"${dev#/dev/mapper/}\" ;;
      lvm|dm) dmsetup remove \"$dev\" ;;
      raid*) mdadm --stop \"$dev\" ;;
      part|disk|loop) wipefs --all --force \"$dev\" ;;
    esac
  done
  for disk; do partprobe \"$disk\"; done
  udevadm settle
}")

(define (destroy-disks-argv devices)
  "Return the command that runs the destroy-disks step for DEVICES."
  (append (list "sh" "-c"
                (string-append "set -eu\n" %destroy-function
                               "\nparti_destroy \"$@\"\n")
                "parti-destroy")
          devices))

(define (step->shell step)
  "Return STEP as one line of shell."
  (match step
    (('comment text) (string-append "# " text))
    (('run argv ...) (argv->shell argv))
    (('try argv ...) (string-append (argv->shell argv) " || true"))
    (('destroy-disks devices ...)
     (string-join (cons "parti_destroy" (map shell-quote devices)) " "))
    (('unless-ok (test ...) inner)
     (string-append (argv->shell test) " || " (step->shell inner)))
    (('fail-if (test ...) message)
     (string-append "if " (argv->shell test) "; then echo "
                    (shell-quote (string-append "parti: " message))
                    " >&2; exit 1; fi"))
    (('if-ok (test ...) inner)
     (string-append "if " (argv->shell test) "; then "
                    (step->shell inner) "; fi"))))

(define* (render-plan plan #:key (port (current-output-port)) (title #f))
  "Write PLAN to PORT as a shell script."
  (format port "#!/bin/sh~%")
  (when title
    (format port "# ~a~%" title))
  (format port "set -eu~%")
  (when (any (lambda (step) (eq? (car step) 'destroy-disks)) plan)
    (format port "~%~a~%" %destroy-function))
  (for-each (lambda (step)
              (when (eq? (car step) 'comment)
                (newline port))
              (format port "~a~%" (step->shell step)))
            plan))

(define (system-runner argv)
  "Run ARGV, inheriting the terminal, and return its exit status."
  (let ((status (apply system* argv)))
    (or (status:exit-val status) 1)))

(define (make-recording-runner . responses)
  "Return two values: a runner that records every command it is given and
answers with the status that RESPONSES (a procedure taking ARGV, or nothing
for always 0) gives, and a thunk returning the recorded commands in order."
  (let ((recorded '())
        (respond (match responses
                   (() (const 0))
                   ((proc) proc))))
    (values (lambda (argv)
              (set! recorded (cons argv recorded))
              (respond argv))
            (lambda () (reverse recorded)))))

(define* (execute-plan plan #:key (runner system-runner)
                       (log (current-error-port)))
  "Execute PLAN with RUNNER, echoing each command to LOG.  Stop with a
disko-error at the first command that fails."
  (define (run argv)
    (format log "+ ~a~%" (argv->shell argv))
    (force-output log)
    (let ((status (runner argv)))
      (unless (zero? status)
        (disko-error "command failed with exit status ~a: ~a"
                     status (argv->shell argv)))))
  (define (test argv)
    (zero? (runner argv)))
  (define (exec step)
    (match step
      (('comment text) (format log "# ~a~%" text))
      (('run argv ...) (run argv))
      (('destroy-disks devices ...)
       (format log "+ ~a~%" (step->shell step))
       (let ((status (runner (destroy-disks-argv devices))))
         (unless (zero? status)
           (disko-error "destroying ~a failed with exit status ~a"
                        (string-join devices ", ") status))))
      (('try argv ...)
       (format log "+ ~a || true~%" (argv->shell argv))
       (runner argv))
      (('unless-ok (t ...) inner) (unless (test t) (exec inner)))
      (('fail-if (t ...) message) (when (test t) (disko-error "~a" message)))
      (('if-ok (t ...) inner) (when (test t) (exec inner)))))
  (for-each exec plan))
