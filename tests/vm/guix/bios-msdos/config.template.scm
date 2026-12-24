;; Install test: the test replaces the placeholder line below with the output
;; of 'parti os-config disk.scm', the way the README describes pasting it.
(use-modules (gnu))

(operating-system
  (host-name "parti-test")
  (timezone "Etc/UTC")
  (locale "en_US.utf8")
  (kernel-arguments '("console=ttyS0,115200"))
  @PARTI-FIELDS@
  (services %base-services))
