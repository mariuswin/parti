;;; Golden-file tests: render every example and compare with tests/fixtures/.
;;; Run with: guile --no-auto-compile -L . tests/fixtures.scm
;;; Set GUIX_DISKO_UPDATE_FIXTURES=1 to rewrite the fixtures after a
;;; deliberate change, then review the diff.
;;; SPDX-License-Identifier: MIT

(use-modules (guix-disko layout)
             (guix-disko plan)
             (guix-disko steps)
             (guix-disko os-config)
             (ice-9 ftw)
             (ice-9 rdelim)
             (ice-9 textual-ports))

(define update? (getenv "GUIX_DISKO_UPDATE_FIXTURES"))

(define (examples)
  (map (lambda (f) (string-append "examples/" f))
       (sort (scandir "examples" (lambda (f) (string-suffix? ".scm" f)))
             string<?)))

(define (outputs file)
  "Return (FIXTURE-NAME . TEXT) pairs for FILE."
  (let ((layout (read-disks file))
        (base (basename file ".scm")))
    (define (render mode)
      (call-with-output-string
        (lambda (port)
          (render-plan (mode->plan mode layout) #:port port))))
    (list (cons (string-append base ".destroy.sh") (render '(destroy)))
          (cons (string-append base ".format.sh") (render '(format)))
          (cons (string-append base ".mount.sh") (render '(mount)))
          (cons (string-append base ".unmount.sh") (render '(unmount)))
          (cons (string-append base ".os-config.scm")
                (call-with-output-string
                  (lambda (port)
                    (write-os-config layout #:port port #:source file)))))))

(define failures 0)

(for-each
 (lambda (file)
   (for-each
    (lambda (output)
      (let ((fixture (string-append "tests/fixtures/" (car output)))
            (text (cdr output)))
        (cond (update?
               (call-with-output-file fixture (lambda (p) (display text p)))
               (format #t "updated ~a~%" fixture))
              ((not (file-exists? fixture))
               (set! failures (+ failures 1))
               (format #t "FAIL ~a: missing fixture~%" fixture))
              ((string=? text (call-with-input-file fixture get-string-all))
               (format #t "ok   ~a~%" fixture))
              (else
               (set! failures (+ failures 1))
               (format #t "FAIL ~a: output differs; actual output:~%~a~%"
                       fixture text)))))
    (outputs file)))
 (examples))

(format #t "~a fixture failure(s)~%" failures)
(exit (zero? failures))
