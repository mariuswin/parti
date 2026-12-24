;;; guix-disko --- declarative disk layouts for GNU Guix System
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

(define-module (guix-disko plan)
  #:use-module (guix-disko dsl)
  #:use-module (srfi srfi-1)
  #:use-module (ice-9 match)
  #:use-module (ice-9 regex)
  #:export (shell-quote
            step->shell
            render-plan
            execute-plan
            system-runner
            make-recording-runner))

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

(define (step->shell step)
  "Return STEP as one line of shell."
  (match step
    (('comment text) (string-append "# " text))
    (('run argv ...) (argv->shell argv))
    (('try argv ...) (string-append (argv->shell argv) " || true"))
    (('unless-ok (test ...) inner)
     (string-append (argv->shell test) " || " (step->shell inner)))
    (('if-ok (test ...) inner)
     (string-append "if " (argv->shell test) "; then "
                    (step->shell inner) "; fi"))))

(define* (render-plan plan #:key (port (current-output-port)) (title #f))
  "Write PLAN to PORT as a shell script."
  (format port "#!/bin/sh~%")
  (when title
    (format port "# ~a~%" title))
  (format port "set -eu~%")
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
      (('try argv ...)
       (format log "+ ~a || true~%" (argv->shell argv))
       (runner argv))
      (('unless-ok (t ...) inner) (unless (test t) (exec inner)))
      (('if-ok (t ...) inner) (when (test t) (exec inner)))))
  (for-each exec plan))
