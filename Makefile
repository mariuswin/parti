GUILE ?= guile
GUIX ?= guix
SHELLCHECK ?= shellcheck
RUN = $(GUILE) --no-auto-compile -L .

.PHONY: check unit fixtures shellcheck check-guix update-fixtures

## Plain Guile tests: no Guix, no disks, no root.
check: unit fixtures shellcheck

unit:
	$(RUN) tests/unit.scm

fixtures:
	$(RUN) tests/fixtures.scm

shellcheck:
	$(SHELLCHECK) tests/fixtures/*.sh

## Evaluate the generated configuration against real Guix records
## (needs the guix command, not the daemon).
check-guix:
	$(GUIX) repl -L . -- tests/guix.scm

update-fixtures:
	GUIX_DISKO_UPDATE_FIXTURES=1 $(RUN) tests/fixtures.scm
