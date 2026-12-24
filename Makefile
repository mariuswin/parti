GUILE ?= guile
GUIX ?= guix
SHELLCHECK ?= shellcheck
RUN = $(GUILE) --no-auto-compile -L modules

.PHONY: check unit fixtures destroy shellcheck check-guix update-fixtures

## Plain Guile tests: no Guix, no disks, no root.
check: unit fixtures destroy shellcheck

unit:
	$(RUN) tests/unit.scm

fixtures:
	$(RUN) tests/fixtures.scm

destroy:
	sh tests/destroy.sh

shellcheck:
	$(SHELLCHECK) tests/fixtures/*.sh tests/destroy.sh

## Evaluate the generated configuration against real Guix records
## (needs the guix command, not the daemon).
check-guix:
	$(GUIX) repl -L modules -- tests/guix.scm

update-fixtures:
	PARTI_UPDATE_FIXTURES=1 $(RUN) tests/fixtures.scm
