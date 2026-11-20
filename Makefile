# tam-bud — non-pacman, rootstock-agnostic Tamlinux bootstrap
REPOS   ?= ..
BUILD   ?= build
DESTDIR ?=
PYTHON  ?= /usr/bin/python3

.PHONY: all build install uninstall check-deps test clean

all: build

build:
	$(PYTHON) -I -B tools/build_bud.py --repos "$(REPOS)" --out "$(BUILD)"

check-deps: build
	@if ldd "$(BUILD)/usr/bin/tam" | grep -q libtam; then \
		echo "tam-bud: /usr/bin/tam must link libtam statically" >&2; \
		ldd "$(BUILD)/usr/bin/tam" >&2; \
		exit 1; \
	fi
	@echo "tam-bud: /usr/bin/tam has zero libtam shared dependencies"

install: build check-deps
	install -Dm755 "$(BUILD)/usr/bin/tam" "$(DESTDIR)/usr/bin/tam"
	rm -rf "$(DESTDIR)/usr/share/doc/tamlinux"
	install -d "$(DESTDIR)/usr/share/doc/tamlinux"
	cp -R "$(BUILD)/usr/share/doc/tamlinux/." "$(DESTDIR)/usr/share/doc/tamlinux/"

uninstall:
	rm -f "$(DESTDIR)/usr/bin/tam"
	rm -rf "$(DESTDIR)/usr/share/doc/tamlinux"

test: build check-deps
	$(PYTHON) -B -m unittest discover -s tests -p 'test_*.py' -v

clean:
	rm -rf "$(BUILD)"
