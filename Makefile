# tam - the Tamlinux command
#
# Builds the command against an installed libtam. The library is a separate
# dependency and is never built or modified by this Makefile.
#
# libtam 0.24.1 or later and libtam-render are linked statically. Find them with
# `pkg-config libtam`, wherever it is installed; add
# <prefix>/lib/pkgconfig to PKG_CONFIG_PATH for a prefix outside pkg-config's
# default path. Set LIBTAM_PREFIX to name the install prefix instead, or
# LIBTAM_CFLAGS, LIBTAM_LIBS and LIBTAM_RENDER_LIBS directly for a custom layout.
#
# Two workstream lanes build independently:
#   make command   the C binary, linking libtam
#   make corpus    the knowledge corpus index
# `make` (or `make all`) builds both. See docs/plans/development.md.

CC       ?= cc
CFLAGS   ?= -O2 -Wall -Wextra -Wpedantic -std=c17
# libtam 0.15.0 and later set no feature macros; tam uses GNU and
# POSIX.1-2008 interfaces.
override CPPFLAGS += -D_GNU_SOURCE

# Development installs go to the user prefix $(HOME)/.local: ~/.local/bin
# precedes /usr/bin and needs no root. /usr/local is retired on Tamlinux, and
# Nix detection no longer applies. Packaging recipes pass PREFIX explicitly.
# Plain `make install` (neither PREFIX nor DESTDIR supplied) starts guided
# Tamlinux installation via Grow; explicit PREFIX or DESTDIR stays noninteractive.
PREFIX_EXPLICIT := $(if $(filter-out undefined,$(origin PREFIX)),yes,)
ifndef PREFIX
  PREFIX := $(HOME)/.local
endif

BINDIR   ?= $(PREFIX)/bin
CULTIVAR_ROOT ?=
DOCDIR ?= $(PREFIX)/share/doc
DATADIR  ?= $(PREFIX)/share/doc/tamlinux/knowledge
MANDIR   ?= $(PREFIX)/share/man
WIPEDIR ?= $(PREFIX)/share/tamlinux/wipe
BASHCOMPDIR ?= $(PREFIX)/share/bash-completion/completions

PKG_CONFIG ?= pkg-config
ifdef LIBTAM_PREFIX
ifeq ($(origin LIBTAM_CFLAGS),undefined)
  LIBTAM_CFLAGS := -I$(LIBTAM_PREFIX)/include
endif
ifeq ($(origin LIBTAM_LIBS),undefined)
  LIBTAM_LIBS := -L$(LIBTAM_PREFIX)/lib -ltam
endif
LIBTAM_ERROR := $(if $(shell grep -s -l tam_html_document_from_text $(LIBTAM_PREFIX)/include/tam_render.h),,LIBTAM_PREFIX=$(LIBTAM_PREFIX) has no libtam-render 0.24.1 or later)
else ifeq ($(origin LIBTAM_LIBS),undefined)
LIBTAM_FOUND := $(shell $(PKG_CONFIG) --atleast-version=0.24.1 libtam 2>/dev/null && echo yes)
ifeq ($(origin LIBTAM_CFLAGS),undefined)
  LIBTAM_CFLAGS := $(if $(LIBTAM_FOUND),$(shell $(PKG_CONFIG) --cflags libtam))
endif
LIBTAM_LIBS  := $(if $(LIBTAM_FOUND),$(shell $(PKG_CONFIG) --libs libtam))
LIBTAM_ERROR := $(if $(LIBTAM_FOUND),,$(PKG_CONFIG) cannot find libtam 0.24.1 or later)
endif

override CPPFLAGS += -D_FILE_OFFSET_BITS=64
LIBTAM_RENDER_LIBS ?= -ltam-render
COMMAND_LIBTAM_LIBS = $(LIBTAM_RENDER_LIBS) $(LIBTAM_LIBS)

LDFLAGS  ?=
LDLIBS   ?= -lz
ifeq ($(origin TERMINFO_CFLAGS),undefined)
  TERMINFO_CFLAGS := $(shell $(PKG_CONFIG) --cflags ncursesw 2>/dev/null)
endif
ifeq ($(origin TERMINFO_LIBS),undefined)
  TERMINFO_LIBS := $(shell $(PKG_CONFIG) --libs ncursesw 2>/dev/null || echo -ltinfo)
endif

LUA ?= lua5.5
TIMING ?= 1
export TIMING
CORPUS_LUA ?= $(or $(shell command -v tam-moon 2>/dev/null),$(LUA))
ifeq ($(strip $(LUA_CPATH_5_5)),)
  ifneq ($(HOME),)
    export LUA_CPATH_5_5 := $(HOME)/.local/lib/lua/5.5/?.so;;
  endif
endif
BUILD ?= build
REPOS ?= ..
GROW_WORK ?= $(BUILD)/grow
TAM_ALOT_SRC ?=
TEST_ALOT_SRC = $(or $(TAM_ALOT_SRC),$(wildcard ../tam-alot))
AUTO_ALOT_SRC = $(or $(TAM_ALOT_SRC),$(wildcard ../tam-alot))
ASSEMBLE = $(CORPUS_LUA) tools/assemble-corpus.lua $(if $(TAM_ALOT_SRC),--alot "$(TAM_ALOT_SRC)")
ASSEMBLE_DEV = $(CORPUS_LUA) tools/assemble-corpus.lua $(if $(AUTO_ALOT_SRC),--alot "$(AUTO_ALOT_SRC)")
PREVIEW_READER = $(or $(TAM_READER),$(wildcard $(TAM)),$(shell command -v tam 2>/dev/null))
TAM      := $(BUILD)/tam
TAM_GO   := $(BUILD)/tam-go
TAM_GROW := $(BUILD)/tam-grow
TAM_WIPE := $(BUILD)/tam-wipe
HELP_SRC := src/tam.c src/identity.c src/documentation.c src/doc_avail.c src/corpus.c src/views.c src/template.c src/address.c src/html.c src/html_scan.c src/render.c src/sandbox.c src/display.c src/pager.c src/pager_draw.c src/pager_input.c src/pager_links.c src/pager_nav.c src/pager_search.c src/pager_screen.c src/external.c src/terminal.c src/man.c src/index.c src/depth.c src/fold.c src/ask.c src/info.c src/discovery.c src/tldr.c src/archwiki.c src/guide_window.c
ifdef ATOM_PREFIX
  override CPPFLAGS += -DTAM_GUIDE_GUI -I$(ATOM_PREFIX)/include
  GUIDE_LIBS = $(ATOM_PREFIX)/lib/libatom.a -ltam-keymap -lm
  GUIDE_TEST = $(BUILD)/test-guide-window
endif
GO_SRC   := src/go_main.c src/start_cmd.c src/start/frame.c src/start/input.c src/start/menu.c src/start/run.c src/start/screen.c src/start/util.c src/run_cmd.c src/doc_avail.c src/identity.c
GROW_SRC := src/grow_main.c src/upgrade.c src/install.c src/look_hw.c src/where.c src/identity.c
WIPE_SRC := src/wipe_main.c src/wipe.c
SRC      := $(sort $(HELP_SRC) $(GO_SRC) $(GROW_SRC) $(WIPE_SRC))
INDEX := knowledge/index.tsv knowledge/index.json knowledge/index.parents.tsv knowledge/index.kinds.tsv knowledge/index.skills.tsv knowledge/index.paths.tsv knowledge/index.search.tsv knowledge/index.anchors.tsv knowledge/coverage.json knowledge/metrics.json knowledge/component-coverage.json

OBJS      := $(SRC:src/%.c=$(BUILD)/%.o)
TAM_OBJS  := $(if $(filter command line,$(origin SRC)),$(OBJS),$(HELP_SRC:src/%.c=$(BUILD)/%.o))
GO_OBJS   := $(GO_SRC:src/%.c=$(BUILD)/%.o)
GROW_OBJS := $(GROW_SRC:src/%.c=$(BUILD)/%.o)
WIPE_OBJS := $(WIPE_SRC:src/%.c=$(BUILD)/%.o)
TEST_OBJS := $(filter-out $(BUILD)/tam.o $(BUILD)/identity.o,$(TAM_OBJS)) $(BUILD)/tam-test.o $(BUILD)/identity-test.o
GROW_TEST_OBJS := $(filter-out $(BUILD)/identity.o,$(GROW_OBJS)) $(BUILD)/identity-test.o
COMMAND_BINS := $(TAM) $(if $(filter-out command line,$(origin SRC)),$(TAM_GO) $(TAM_GROW) $(TAM_WIPE))

# The timer needs Lua 5.5 with the bit and ffi modules that tam-moon installs.
# Without them, or with "make MAKE_TIMER=", the same stages run without
# progress lines, times, stall checks or the block on sudo and pkexec in tests.
ifneq ($(origin MAKE_TIMER),command line)
MAKE_TIMER  := $(LUA) $(CURDIR)/tools/make-timer.lua
ifneq ($(shell TAM_MAKE_STAGE_WAIT_FILE= $(MAKE_TIMER) wait true >/dev/null 2>&1 && echo yes),yes)
MAKE_TIMER  :=
ifeq ($(MAKELEVEL),0)
$(warning no timing, stall checks or root block: $(LUA) cannot load bit and ffi; install tam-moon)
endif
endif
endif
RUN_SESSION  = $(if $(MAKE_TIMER),$(MAKE_TIMER) session,sh -c 'shift; exec "$$@"' _)
RUN_STAGE    = $(if $(MAKE_TIMER),$(MAKE_TIMER) run,sh -c 'shift; exec "$$@"' _)
RUN_EACH     = $(if $(MAKE_TIMER),$(MAKE_TIMER) each,sh -c 'shift; for c; do sh -c "$$c" || exit 1; done' _)
# Build stages use every CPU, or share the jobs of an outer "make -j".
JOBS        ?= $(shell nproc)
PAR          = $(if $(findstring jobserver,$(MAKEFLAGS)),,-j$(JOBS))

# A build from a Git checkout reports its commit in --version; packaged
# builds have no .git and report the plain version. Only the command's own
# paths count as dirty: a corpus-only edit must not change the command's
# embedded build id.
TAM_SOURCES := src bin completions Makefile source-build.json
ifeq ($(origin TAM_SOURCE_DIRTY),undefined)
  TAM_SOURCE_DIRTY := $(if $(strip $(shell git -C "$(CURDIR)" status --porcelain -- $(TAM_SOURCES) 2>/dev/null)),1,0)
endif
ifeq ($(origin TAM_BUILD_ID),undefined)
  TAM_BUILD_ID := $(or $(shell git -C "$(CURDIR)" log -n 1 --format=%h -- $(TAM_SOURCES) 2>/dev/null),$(shell git -C "$(CURDIR)" describe --always 2>/dev/null))$(if $(filter 1,$(TAM_SOURCE_DIRTY)),-dirty)
endif
ifeq ($(origin TAM_SOURCE_REVISION),undefined)
  TAM_SOURCE_REVISION := $(or $(shell git -C "$(CURDIR)" log -n 1 --format=%H -- $(TAM_SOURCES) 2>/dev/null),$(shell git -C "$(CURDIR)" rev-parse HEAD 2>/dev/null))
endif

# `override` matters: the flags above are override assignments, so a plain
# `+=` here is silently ignored by make and the binary falls back to the
# packaged corpus instead of the prefix it was installed under.
override CPPFLAGS += -DTAM_CULTIVAR_ROOT=\"$(CULTIVAR_ROOT)\" -DTAM_DOCDIR=\"$(DOCDIR)\"
override CPPFLAGS += -DTAM_DATADIR=\"$(DATADIR)\"
IDENTITY_FLAGS = -DTAM_BUILD=\"$(TAM_BUILD_ID)\" -DTAM_SOURCE_REVISION=\"$(TAM_SOURCE_REVISION)\" -DTAM_SOURCE_DIRTY=$(TAM_SOURCE_DIRTY)
COMPILE_CONFIG = $(CC) $(CPPFLAGS) $(CFLAGS) $(TERMINFO_CFLAGS) $(LIBTAM_CFLAGS)
LINK_CONFIG = $(CC) $(LDFLAGS) $(GUIDE_LIBS) $(COMMAND_LIBTAM_LIBS) $(LDLIBS) $(TERMINFO_LIBS)
ifeq ($(origin LIBTAM_ARCHIVE),undefined)
  LIBTAM_ARCHIVE := $(or $(filter %.a,$(LIBTAM_LIBS)),$(wildcard $(if $(LIBTAM_PREFIX),$(LIBTAM_PREFIX)/lib,$(shell $(PKG_CONFIG) --variable=libdir libtam 2>/dev/null))/libtam.a))
endif
ifeq ($(origin LIBTAM_RENDER_ARCHIVE),undefined)
  LIBTAM_RENDER_ARCHIVE := $(or $(filter %.a,$(LIBTAM_RENDER_LIBS)),$(wildcard $(dir $(LIBTAM_ARCHIVE))libtam-render.a))
endif
TAM_READER ?=
CORPUS_CACHE ?= 1
export CORPUS_CACHE TAM_READER SKIP_COVERAGE_CHECK

.PHONY: help all _all _all-bootstrap command _command corpus _corpus corpus-check _corpus-check corpus-identity metrics dev update preview bench-corpus \
	check-repo check-clean-tree test test-command corpus-and-test check sanitize \
	build check-deps install _install-noninteractive _install-layout uninstall _uninstall install-bud uninstall-bud install-corpus install-corpus-dev uninstall-corpus install-full uninstall-full clean _clean \
	grow-guide grow-preflight grow-deps grow-build grow-delivery grow-install grow-rollback grow-verify test-grow \
	libtam-check FORCE _test _test-full _test-command _command-checks _corpus-and-test _check corpus-tool-tests

# Whole project (default): the command and the corpus index when libtam is
# installed; on a bare rootstock without libtam, build the standalone static bud.
ifeq ($(LIBTAM_ERROR),)
all:
	+@$(RUN_SESSION) "tam-bud: all" $(MAKE) --no-print-directory _all

_all: _command _corpus
else
all:
	+@$(RUN_SESSION) "tam-bud: all" $(MAKE) --no-print-directory _all-bootstrap

_all-bootstrap:
	@$(RUN_STAGE) "Build bootstrap bud" $(MAKE) $(PAR) --no-print-directory build
	@printf '%s\n' \
	  'tam-bud built for bare rootstock (static /usr/bin/tam + Volume 0 essential Guide).' \
	  'Next: run "make install" for guided Tamlinux installation.'
endif

help:
	@printf '%s\n' \
	  'tam-bud Makefile targets:' \
	  '' \
	  '  Build lanes:' \
	  '    all              Build the C command and assemble the corpus (default)' \
	  '    command          Build $(TAM) (C command lane)' \
	  '    corpus           Assemble the knowledge corpus into $(BUILD)/guide' \
	  '    corpus-check     Validate the assembled corpus with $(TAM)' \
	  '    corpus-identity  Print/update the corpus build id' \
	  '    metrics          Print corpus metrics (pages, words, sandbox/quiz/orphans) from the build' \
	  '    build            Build the rootstock-agnostic bud payload into $(BUILD)/bootstrap' \
	  '    sanitize         Build $(BUILD)/sanitize/tam with ASan + UBSan' \
	  '' \
	  '  Tests & checks:' \
	  '    test             Run bootstrap check-deps, command/corpus tests, and lifecycle test' \
	  '    test-command     Run command integration/C/golden tests and check-repo' \
	  '    corpus-and-test  Run corpus-check, corpus tool unit tests, and check-repo' \
	  '    test-grow        Run Grow Lua test suites' \
	  '    check            Run full suite (command, corpus, guard tests, test-grow, check-repo)' \
	  '    check-repo       Verify repository metadata, versions, and lane rules' \
	  '    lint-review      Lint with the extended first-mention list (full-corpus review)' \
	  '    bench-corpus     Benchmark incremental vs cold corpus builds' \
	  '' \
	  '  Developer workflow:' \
	  '    dev              Interactive developer loop (DRY_RUN=1 to preview)' \
	  '    update           Non-interactive corpus update (MINOR=1, SUMMARY=..., NO_PUSH=1, DRY_RUN=1)' \
	  '    preview          Open a corpus page (PAGE=<path-or-topic>)' \
	  '' \
	  '  Install / uninstall:' \
	  '    install            Guided Tamlinux installation (plain); or noninteractive install when PREFIX/DESTDIR is set' \
	  '    uninstall          Remove full layout from $$(DESTDIR)$$(PREFIX)' \
	  '    install-bud        Install static bud payload to $$(DESTDIR)/usr/{bin/tam,share/doc/tamlinux}' \
	  '    uninstall-bud      Remove static bud payload from $$(DESTDIR)/usr' \
	  '    install-full       Clean-tree install to $$(DESTDIR)$$(PREFIX) (requires TAM_ALOT_SRC=...)' \
	  '    uninstall-full     Remove full layout from $$(DESTDIR)$$(PREFIX)' \
	  '    install-corpus     Install assembled corpus from clean tree to $$(DESTDIR)$$(DATADIR)' \
	  '    install-corpus-dev Install uncommitted combined corpus to $$(DESTDIR)$$(DATADIR) (no C build)' \
	  '    uninstall-corpus   Remove installed corpus from $$(DESTDIR)$$(DATADIR)' \
	  '    clean              Remove $(BUILD)' \
	  '' \
	  '  Grow targets:' \
	  '    grow-preflight | grow-deps | grow-build | grow-delivery | grow-install | grow-rollback | grow-verify' \
	  '' \
	  '  Key variables: PREFIX=$(PREFIX) DESTDIR= REPOS=$(REPOS) TAM_ALOT_SRC= LIBTAM_PREFIX='

dev: ; @$(LUA) tools/dev.lua $(if $(DRY_RUN),--dry-run)

# Non-interactive single-command corpus update: edit knowledge/ in tam-bud
# and/or the sibling tam-alot, then run `make update`. See tools/update.lua.
# MINOR=1 takes the minor bump, SUMMARY= overrides the commit subject,
# NO_PUSH=1 skips the dev push, DRY_RUN=1 previews without changing anything.
update: ; @$(LUA) tools/update.lua $(if $(MINOR),--minor) $(if $(SUMMARY),--summary "$(SUMMARY)") --prefix "$(PREFIX)" $(if $(NO_PUSH),--no-push) $(if $(DRY_RUN),--dry-run) $(if $(TAM_ALOT_SRC),--alot "$(TAM_ALOT_SRC)")

preview: $(if $(PREVIEW_READER),,command) corpus
	@test -n "$(PAGE)" || { printf '%s\n' 'Usage: make preview PAGE=<path-or-topic>' >&2; exit 1; }
	@TAM_KNOWLEDGE_DIR="$(abspath $(BUILD)/guide)" "$(or $(PREVIEW_READER),$(TAM))" show "$(PAGE)"

bench-corpus:
	@$(LUA) tools/bench-corpus.lua $(if $(TAM_READER),--reader "$(TAM_READER)")

# --- command lane: the C binary, no corpus regeneration -------------------
command:
	+@$(RUN_SESSION) "tam-bud: command" $(MAKE) --no-print-directory _command

_command:
	@$(RUN_STAGE) "Build tam commands" $(MAKE) $(PAR) --no-print-directory $(COMMAND_BINS)
$(BUILD)/start_cmd.o: private CPPFLAGS += -I$(BUILD)
$(BUILD)/start_cmd.o: $(BUILD)/go_catalog.h
$(BUILD)/go_catalog.h: data/start/menu.json | $(BUILD)/.directory
	@od -An -v -tu1 $< | awk '{ for (i=1; i<=NF; i++) printf "%s,", $$i; print "" }' > $@

$(BUILD)/%.o: src/%.c $(BUILD)/compile-config | $(BUILD)/.directory libtam-check
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(CFLAGS) $(TERMINFO_CFLAGS) $(LIBTAM_CFLAGS) -MMD -MP -c $< -o $@

# Only these objects consume changing checkout identity, keeping other objects warm.
$(BUILD)/tam.o $(BUILD)/upgrade.o: private CPPFLAGS += $(IDENTITY_FLAGS)
$(BUILD)/tam.o $(BUILD)/upgrade.o: $(BUILD)/identity-config

$(TAM): $(TAM_OBJS) $(filter %.a,$(GUIDE_LIBS)) $(LIBTAM_ARCHIVE) $(LIBTAM_RENDER_ARCHIVE) $(BUILD)/link-config | $(BUILD)/.directory
	$(CC) $(TAM_OBJS) $(LDFLAGS) $(GUIDE_LIBS) $(COMMAND_LIBTAM_LIBS) $(LDLIBS) $(TERMINFO_LIBS) -o $@

$(TAM_GO): $(GO_OBJS) $(LIBTAM_ARCHIVE) $(BUILD)/link-config | $(BUILD)/.directory
	$(CC) $(GO_OBJS) $(LDFLAGS) $(LIBTAM_LIBS) $(LDLIBS) -o $@

$(TAM_GROW): $(GROW_OBJS) $(LIBTAM_ARCHIVE) $(BUILD)/link-config | $(BUILD)/.directory
	$(CC) $(GROW_OBJS) $(LDFLAGS) $(LIBTAM_LIBS) $(LDLIBS) -o $@

$(TAM_WIPE): $(WIPE_OBJS) $(LIBTAM_ARCHIVE) $(BUILD)/link-config | $(BUILD)/.directory
	$(CC) $(WIPE_OBJS) $(LDFLAGS) $(LIBTAM_LIBS) $(LDLIBS) -o $@

# Exercise per-user identity independently of the host's active cultivar.
$(BUILD)/tam-test.o: src/tam.c $(BUILD)/compile-config $(BUILD)/identity-config | $(BUILD)/.directory libtam-check
	$(CC) $(CPPFLAGS) $(IDENTITY_FLAGS) $(CFLAGS) $(TERMINFO_CFLAGS) $(LIBTAM_CFLAGS) -DTAM_GROW_BIN=\"tam-grow-test\" -MMD -MP -c $< -o $@

$(BUILD)/test-guide-window: tests/test_guide_window.c src/guide_window.c $(filter-out $(BUILD)/tam.o $(BUILD)/guide_window.o,$(TAM_OBJS)) $(filter %.a,$(GUIDE_LIBS)) $(LIBTAM_ARCHIVE) $(LIBTAM_RENDER_ARCHIVE)
	$(CC) $(CPPFLAGS) $(CFLAGS) $(LIBTAM_CFLAGS) $< $(filter %.o,$^) $(LDFLAGS) $(GUIDE_LIBS) $(COMMAND_LIBTAM_LIBS) $(LDLIBS) $(TERMINFO_LIBS) -o $@

$(BUILD)/identity-test.o: src/identity.c $(BUILD)/compile-config | $(BUILD)/.directory libtam-check
	$(CC) $(CPPFLAGS) $(CFLAGS) $(TERMINFO_CFLAGS) $(LIBTAM_CFLAGS) -DTAM_ACTIVE_CULTIVAR_ROOT=\"\" -MMD -MP -c $< -o $@

$(BUILD)/tam-grow-test: $(GROW_TEST_OBJS) $(LIBTAM_ARCHIVE) $(BUILD)/link-config | $(BUILD)/.directory
	$(CC) $(GROW_TEST_OBJS) $(LDFLAGS) $(LIBTAM_LIBS) $(LDLIBS) -o $@

$(BUILD)/tam-test: $(TEST_OBJS) $(filter %.a,$(GUIDE_LIBS)) $(BUILD)/tam-grow-test $(LIBTAM_ARCHIVE) $(LIBTAM_RENDER_ARCHIVE) $(BUILD)/link-config | $(BUILD)/.directory
	$(CC) $(TEST_OBJS) $(LDFLAGS) $(GUIDE_LIBS) $(COMMAND_LIBTAM_LIBS) $(LDLIBS) $(TERMINFO_LIBS) -o $@

$(BUILD)/test_wipe: tests/test_wipe.c $(BUILD)/wipe.o $(LIBTAM_ARCHIVE) $(BUILD)/compile-config $(BUILD)/link-config | $(BUILD)/.directory libtam-check
	$(CC) $(CPPFLAGS) $(CFLAGS) $(LIBTAM_CFLAGS) -MMD -MP -MF $(BUILD)/test_wipe.d tests/test_wipe.c $(BUILD)/wipe.o $(LDFLAGS) $(LIBTAM_LIBS) $(LDLIBS) -o $@

$(BUILD)/test_look: tests/test_look.c $(BUILD)/look_hw.o $(LIBTAM_ARCHIVE) $(BUILD)/compile-config $(BUILD)/link-config | $(BUILD)/.directory libtam-check
	$(CC) $(CPPFLAGS) $(CFLAGS) $(LIBTAM_CFLAGS) -MMD -MP -MF $(BUILD)/test_look.d tests/test_look.c $(BUILD)/look_hw.o $(LDFLAGS) $(LIBTAM_LIBS) $(LDLIBS) -o $@

$(BUILD)/test_start: tests/test_start.c $(BUILD)/start/frame.o $(BUILD)/start/menu.o $(BUILD)/start/screen.o $(BUILD)/start/util.o $(LIBTAM_ARCHIVE) $(BUILD)/compile-config $(BUILD)/link-config | $(BUILD)/.directory libtam-check
	$(CC) $(CPPFLAGS) $(CFLAGS) $(LIBTAM_CFLAGS) -MMD -MP -MF $(BUILD)/test_start.d tests/test_start.c $(BUILD)/start/frame.o $(BUILD)/start/menu.o $(BUILD)/start/screen.o $(BUILD)/start/util.o $(LDFLAGS) $(LIBTAM_LIBS) $(LDLIBS) -o $@

$(BUILD)/test_template: tests/test_template.c $(BUILD)/template.o $(BUILD)/html.o $(LIBTAM_ARCHIVE) $(LIBTAM_RENDER_ARCHIVE) $(BUILD)/compile-config $(BUILD)/link-config | $(BUILD)/.directory libtam-check
	$(CC) $(CPPFLAGS) $(CFLAGS) $(LIBTAM_CFLAGS) -MMD -MP -MF $(BUILD)/test_template.d tests/test_template.c $(BUILD)/template.o $(BUILD)/html.o $(LDFLAGS) $(COMMAND_LIBTAM_LIBS) $(LDLIBS) -o $@

$(BUILD)/compile-config: FORCE | $(BUILD)/.directory
	@printf '%s\n' '$(COMPILE_CONFIG)' | cmp -s - $@ || printf '%s\n' '$(COMPILE_CONFIG)' > $@

$(BUILD)/link-config: FORCE | $(BUILD)/.directory
	@printf '%s\n' '$(LINK_CONFIG)' | cmp -s - $@ || printf '%s\n' '$(LINK_CONFIG)' > $@

$(BUILD)/identity-config: FORCE | $(BUILD)/.directory
	@printf '%s\n' '$(IDENTITY_FLAGS)' | cmp -s - $@ || printf '%s\n' '$(IDENTITY_FLAGS)' > $@

-include $(OBJS:.o=.d) $(BUILD)/tam-test.d $(BUILD)/identity-test.d $(BUILD)/test_wipe.d $(BUILD)/test_look.d $(BUILD)/test_start.d $(BUILD)/test_template.d

$(BUILD)/.directory:
	mkdir -p $(BUILD)
	@touch $@

# Stop before the compiler does, with what to do instead of a missing tam.h.
libtam-check:
	@if [ -n '$(LIBTAM_ERROR)' ]; then \
		printf '%s\n' 'tam: cannot build the command: $(LIBTAM_ERROR).' \
		'  Install libtam 0.24.1 or later first, or set LIBTAM_PREFIX=<prefix>.' >&2; \
		exit 1; fi

# --- corpus lane: assemble and validate the knowledge corpus --------------
corpus:
	+@$(RUN_SESSION) "tam-bud: corpus" $(MAKE) --no-print-directory _corpus

_corpus:
	@$(RUN_STAGE) "Corpus build" $(ASSEMBLE) --output "$(BUILD)/guide"

corpus-identity:
	@$(LUA) tools/corpus_pipeline.lua identity

metrics: corpus
	@$(CORPUS_LUA) tools/report-corpus-metrics.lua "$(BUILD)/guide/metrics.json"

# Full-corpus review: daily short list plus tools/first-mention-terms-extended.tsv.
lint-review:
	@$(CORPUS_LUA) tools/lint-corpus.lua --review

corpus-check:
	+@$(RUN_SESSION) "tam-bud: corpus-check" $(MAKE) --no-print-directory _corpus-check

_corpus-check: $(if $(TAM_READER),,_command)
	@$(RUN_STAGE) "Corpus checks" env TAM_BUILD_REPOS="$(abspath $(REPOS))" $(ASSEMBLE) --check --reader "$(or $(TAM_READER),$(abspath $(TAM)))"
	@if [ -n "$(TAM_ALOT_SRC)" ]; then $(RUN_STAGE) "Cross-volume manifests" $(CORPUS_LUA) tools/check-volume-manifests.lua --bud "$(CURDIR)" --alot "$(TAM_ALOT_SRC)"; fi

# Direct output requests share the same generation, including under make -j.
$(INDEX): corpus

# Session timing starts before recursive make expands any build prerequisites.
test: check-deps
	+@$(RUN_SESSION) "tam-bud: test" $(MAKE) --no-print-directory _test-full TAM_ALOT_SRC="$(TEST_ALOT_SRC)"

test-command:
	+@$(RUN_SESSION) "tam-bud: test-command" $(MAKE) --no-print-directory _command-checks TAM_ALOT_SRC="$(TEST_ALOT_SRC)"

corpus-and-test:
	+@$(RUN_SESSION) "tam-bud: corpus-and-test" $(MAKE) --no-print-directory _corpus-and-test CORPUS_CACHE=0 TAM_ALOT_SRC="$(TEST_ALOT_SRC)"

check:
	+@$(RUN_SESSION) "tam-bud: check" $(MAKE) --no-print-directory _check TAM_ALOT_SRC="$(TEST_ALOT_SRC)"

_test: _test-command
	+@$(MAKE) --no-print-directory _corpus-check CORPUS_CACHE=0
	+@$(MAKE) --no-print-directory corpus-tool-tests

# The same tests as _test and the lifecycle tests, with the long ones together.
_test-full: _command _corpus $(BUILD)/tam-test $(BUILD)/test_wipe $(BUILD)/test_look $(BUILD)/test_start $(BUILD)/test_template $(GUIDE_TEST)
	@$(RUN_EACH) "Command, tooling and lifecycle tests" $(COMMAND_TESTS) "$(LUA) tests/test_bud_lifecycle.lua" \
		$(if $(SKIP_UNIT_TESTS),,$(foreach t,$(CORPUS_TOOL_TESTS),"$(CORPUS_LUA) tools/lib/test.lua -q $(t)"))
	+@$(MAKE) --no-print-directory _corpus-check CORPUS_CACHE=0

# Each of these runs beside the others.
COMMAND_TESTS = $(foreach p,cli pty search docs views,"env TAM_TEST_KNOWLEDGE_DIR='$(abspath $(BUILD)/guide)' $(LUA) tests/run.lua '$(abspath $(BUILD)/tam-test)' $(p)") \
	$(BUILD)/test_wipe $(BUILD)/test_look $(BUILD)/test_start $(BUILD)/test_template $(GUIDE_TEST) \
	"$(LUA) tools/lib/test.lua -q tests/test_upgrade.lua" "$(LUA) tests/render.lua $(CURDIR)/$(TAM)"

_test-command: _command _corpus $(BUILD)/tam-test $(BUILD)/test_wipe $(BUILD)/test_look $(BUILD)/test_start $(BUILD)/test_template $(GUIDE_TEST)
	@$(RUN_EACH) "Command tests" $(COMMAND_TESTS)

_command-checks: _test-command
	@$(MAKE) --no-print-directory check-repo

_corpus-and-test: _corpus-check
	+@$(MAKE) --no-print-directory corpus-tool-tests
	@$(MAKE) --no-print-directory check-repo

CORPUS_TOOL_TESTS = tools/lib/test_lib.lua $(foreach n,lint_corpus build_index component_coverage corpus_pipeline glossary_index corpus_metrics volume_manifests keybinding_reference,tests/test_$(n).lua)

corpus-tool-tests:
ifeq ($(SKIP_UNIT_TESTS),)
	@$(RUN_EACH) "Corpus tooling unit tests" $(foreach t,$(CORPUS_TOOL_TESTS),"$(CORPUS_LUA) tools/lib/test.lua -q $(t)")
else
	@printf '%s\n' 'tam: tooling unit tests skipped (SKIP_UNIT_TESTS).'
endif

SANITIZE_BUILD := $(BUILD)/sanitize
SANITIZE_CFLAGS := -O1 -g -Wall -Wextra -Wpedantic -std=c17 -fsanitize=address,undefined -fno-omit-frame-pointer
SANITIZE_LDFLAGS := -fsanitize=address,undefined

sanitize: export ASAN_OPTIONS := detect_leaks=0:abort_on_error=1:log_path=$(CURDIR)/$(SANITIZE_BUILD)/asan
sanitize: export UBSAN_OPTIONS := print_stacktrace=1:halt_on_error=1:log_path=$(CURDIR)/$(SANITIZE_BUILD)/ubsan
sanitize:
	@mkdir -p $(SANITIZE_BUILD)
	$(MAKE) command BUILD=$(SANITIZE_BUILD) \
		CFLAGS="$(SANITIZE_CFLAGS)" \
		LDFLAGS="$(SANITIZE_LDFLAGS)"
	@printf '%s\n' 'Sanitized binary: $(SANITIZE_BUILD)/tam'
	@printf '%s\n' 'ASAN_OPTIONS=$(ASAN_OPTIONS)'
	@printf '%s\n' 'UBSAN_OPTIONS=$(UBSAN_OPTIONS)'

check-repo:
	@if [ -d .git ] && [ -d .githooks ]; then git config core.hooksPath .githooks 2>/dev/null || true; fi
	$(LUA) tools/check-repo.lua

_check: _test
	@$(RUN_EACH) "Developer and build guard unit tests" $(foreach t,$(foreach n,dev install_guard check_repo command_build update,tests/test_$(n).lua),"$(LUA) tools/lib/test.lua -q $(t)")
	@$(RUN_EACH) "Grow tests (test-grow)" $(foreach t,$(wildcard tests/grow/test_*.lua),"$(LUA) tests/vendor/tam_test/run.lua $(t)")
	@$(MAKE) --no-print-directory check-repo

# A checkout installs only committed sources, so the installed --version names
# a commit rather than `-dirty`. The check runs after `all`, because rebuilding
# the corpus index can itself dirty the tree: the index records each page's
# commit history, so a page commit leaves it one commit behind until the
# follow-up index commit. Staged installs (DESTDIR) and builds without a .git
# of their own are not checked.
INSTALL_SOURCES := $(TAM_SOURCES) knowledge templates tools
INDEX_FILES     := $(INDEX)

check-clean-tree:
	@[ -n "$(DESTDIR)" ] && exit 0; \
	top=$$(git -C $(CURDIR) rev-parse --show-toplevel 2>/dev/null) || exit 0; \
	[ "$$top" -ef "$(CURDIR)" ] || exit 0; \
	dirty=$$(git -C $(CURDIR) status --porcelain -- $(INSTALL_SOURCES) ':!knowledge/.build_id'); \
	[ -z "$$dirty" ] && exit 0; \
	printf '%s\n' 'tam: refusing to install from a dirty tree:' >&2; \
	printf '%s\n' "$$dirty" | sed 's/^/  /' >&2; \
	if [ -z "$$(git -C $(CURDIR) status --porcelain -- $(INSTALL_SOURCES) ':!knowledge/index.*' ':!knowledge/coverage.json' ':!knowledge/metrics.json' ':!knowledge/component-coverage.json' ':!knowledge/.build_id')" ]; then \
		printf '%s\n' 'Only the regenerated corpus index changed; commit it, then install again:' \
			"  git commit -m 'Refresh corpus index revisions after $$(git -C $(CURDIR) rev-parse --short HEAD)' -- $(INDEX_FILES)" >&2; \
	else \
		printf '%s\n' 'Commit or discard these changes first. Do not install another session'"'"'s uncommitted work.' >&2; \
	fi; \
	exit 1

install-corpus:
	@if [ -z "$(DESTDIR)" ]; then \
		resolved=$$(realpath -m "$(PREFIX)"); \
		if [ "$$resolved" = "/usr/local" ]; then \
			echo "install-corpus: refusing to install to /usr/local (use PREFIX=\$$HOME/.local or /usr)" >&2; \
			exit 1; \
		fi; \
	fi
	@$(MAKE) --no-print-directory check-clean-tree
	$(ASSEMBLE) --output "$(DESTDIR)$(DATADIR)"

install-corpus-dev:
	@if [ -z "$(DESTDIR)" ]; then \
		resolved=$$(realpath -m "$(PREFIX)"); \
		if [ "$$resolved" = "/usr/local" ]; then \
			echo "install-corpus-dev: refusing to install to /usr/local (use PREFIX=\$$HOME/.local or /usr)" >&2; \
			exit 1; \
		fi; \
	fi
	@$(RUN_STAGE) "Dev corpus install" $(ASSEMBLE_DEV) --output "$(DESTDIR)$(DATADIR)"
	@if [ -z "$(DESTDIR)" ]; then \
		tam_bin=$$(command -v tam 2>/dev/null || true); \
		if [ -n "$$tam_bin" ]; then \
			TAM_KNOWLEDGE_DIR="$(DATADIR)" "$$tam_bin" --version; \
			bid=$$(tr -d '[:space:]' < "$(DATADIR)/.build_id" 2>/dev/null || true); \
			plain=$$("$$tam_bin" --version 2>/dev/null || true); \
			if [ -n "$$bid" ] && ! printf '%s\n' "$$plain" | grep -qF "$$bid"; then \
				printf 'Note: active %s reads a different corpus; to use this dev corpus run:\n  export TAM_KNOWLEDGE_DIR="%s"\n' "$$tam_bin" "$(DATADIR)"; \
			fi; \
		fi; \
	fi

uninstall-corpus:
	@if [ -z "$(DESTDIR)" ]; then \
		resolved=$$(realpath -m "$(PREFIX)"); \
		if [ "$$resolved" = "/usr/local" ]; then \
			echo "uninstall-corpus: refusing to remove under /usr/local" >&2; \
			exit 1; \
		fi; \
	fi
	rm -rf "$(DESTDIR)$(DATADIR)"

# --- Grow engine and rootstock-agnostic bud payload -----------------------
grow-guide:
	$(LUA) -E "$(abspath grow/main.lua)" guide --repos "$(REPOS)" --work "$(GROW_WORK)" $(if $(SOURCE),--source "$(SOURCE)") $(if $(MEDIA),--media "$(MEDIA)") $(if $(CULTIVAR),--cultivar "$(CULTIVAR)") $(if $(SOURCE_ROOT),--root "$(SOURCE_ROOT)") $(if $(BUILD_USER),--build-user "$(BUILD_USER)") $(if $(JOBS),--jobs "$(JOBS)") $(if $(ESSENTIAL_ONLY),--essential-only) $(if $(DRY_RUN),--dry-run) $(if $(YES),--yes)

grow-preflight:
	$(LUA) -E "$(abspath grow/main.lua)" preflight --repos "$(REPOS)" --work "$(GROW_WORK)" $(if $(SOURCE_ROOT),--root "$(SOURCE_ROOT)")

grow-deps:
	$(LUA) -E "$(abspath grow/main.lua)" deps $(if $(APPLY),--apply) $(if $(SOURCE_ROOT),--root "$(SOURCE_ROOT)")

grow-build:
	$(LUA) -E "$(abspath grow/main.lua)" build --repos "$(REPOS)" --work "$(GROW_WORK)" $(if $(JOBS),--jobs "$(JOBS)")

grow-delivery:
	@$(LUA) -E "$(abspath grow/main.lua)" delivery --repos "$(REPOS)" --work "$(GROW_WORK)" $(if $(DELIVERY_OUT),> "$(DELIVERY_OUT)")

grow-install:
ifneq ($(strip $(SOURCE_PLAN)),)
	$(LUA) -E "$(abspath grow/main.lua)" transaction install --plan "$(SOURCE_PLAN)"
else
	$(LUA) -E "$(abspath grow/main.lua)" install --repos "$(REPOS)" --work "$(GROW_WORK)" $(if $(SOURCE_ROOT),--root "$(SOURCE_ROOT)")
endif

grow-rollback:
	$(LUA) -E "$(abspath grow/main.lua)" rollback $(if $(DIGEST),--digest "$(DIGEST)") $(if $(SOURCE_ROOT),--root "$(SOURCE_ROOT)")

grow-verify:
	$(LUA) -E "$(abspath grow/main.lua)" verify $(if $(SOURCE_ROOT),--root "$(SOURCE_ROOT)")

test-grow:
	+@$(RUN_SESSION) "tam-bud: test-grow" $(MAKE) --no-print-directory _test-grow

_test-grow:
	@$(RUN_EACH) "Grow tests (test-grow)" $(foreach t,$(wildcard tests/grow/test_*.lua),"$(LUA) tests/vendor/tam_test/run.lua $(t)")

build:
	$(LUA) src/build_bud.lua --repos "$(or $(REPOS),..)" --out "$(BUILD)/bootstrap"

check-deps: build
	@! ldd "$(BUILD)/bootstrap/usr/bin/tam" | grep -q libtam
	@! ldd "$(BUILD)/bootstrap/usr/bin/tam-go" | grep -q libtam
	@! ldd "$(BUILD)/bootstrap/usr/bin/tam-grow" | grep -q libtam
	@! ldd "$(BUILD)/bootstrap/usr/bin/tam-wipe" | grep -q libtam
	@! ldd "$(BUILD)/bootstrap/usr/bin/tam-go" | grep -qE 'libtam-render|libncurses|libtinfo'
	@! ldd "$(BUILD)/bootstrap/usr/bin/tam-grow" | grep -qE 'libtam-render|libncurses|libtinfo'
	@! ldd "$(BUILD)/bootstrap/usr/bin/tam-wipe" | grep -qE 'libtam-render|libncurses|libtinfo'

install-bud: check-deps
	rm -rf "$(DESTDIR)/usr/share/doc/tamlinux"
	install -Dm755 "$(BUILD)/bootstrap/usr/bin/tam" "$(DESTDIR)/usr/bin/tam"
	install -Dm755 "$(BUILD)/bootstrap/usr/bin/tam-go" "$(DESTDIR)/usr/bin/tam-go"
	install -Dm755 "$(BUILD)/bootstrap/usr/bin/tam-grow" "$(DESTDIR)/usr/bin/tam-grow"
	install -Dm755 "$(BUILD)/bootstrap/usr/bin/tam-wipe" "$(DESTDIR)/usr/bin/tam-wipe"
	install -d "$(DESTDIR)/usr/share/doc/tamlinux"
	cp -R "$(BUILD)/bootstrap/usr/share/doc/tamlinux/." "$(DESTDIR)/usr/share/doc/tamlinux/"

uninstall-bud:
	rm -f "$(DESTDIR)/usr/bin/tam" "$(DESTDIR)/usr/bin/tam-go" "$(DESTDIR)/usr/bin/tam-grow" "$(DESTDIR)/usr/bin/tam-wipe"
	rm -rf "$(DESTDIR)/usr/share/doc/tamlinux"

define INSTALL_FULL_LAYOUT
	install -d "$(DESTDIR)$(BINDIR)"
	install -m 755 "$(TAM)" "$(DESTDIR)$(BINDIR)/tam"
	install -m 755 "$(TAM_GO)" "$(DESTDIR)$(BINDIR)/tam-go"
	install -m 755 "$(TAM_GROW)" "$(DESTDIR)$(BINDIR)/tam-grow"
	install -m 755 "$(TAM_WIPE)" "$(DESTDIR)$(BINDIR)/tam-wipe"
	install -m 755 bin/tam-man "$(DESTDIR)$(BINDIR)/tam-man"
	install -m 755 bin/tam-info "$(DESTDIR)$(BINDIR)/tam-info"
	install -m 755 bin/tam-tldr "$(DESTDIR)$(BINDIR)/tam-tldr"
	install -m 755 bin/tam-archwiki "$(DESTDIR)$(BINDIR)/tam-archwiki"
	install -d "$(DESTDIR)$(WIPEDIR)"
	install -m 644 bin/wipe-profiles.json "$(DESTDIR)$(WIPEDIR)/profiles.json"
	install -d "$(DESTDIR)$(PREFIX)/share/tamlinux/start"
	install -m 644 data/start/menu.json "$(DESTDIR)$(PREFIX)/share/tamlinux/start/menu.json"
	install -m 755 bin/tam-upgrade "$(DESTDIR)$(BINDIR)/tam-upgrade"
	rm -rf "$(DESTDIR)$(PREFIX)/lib/tamlinux/grow"
	install -d "$(DESTDIR)$(PREFIX)/lib/tamlinux/grow"
	install -m 644 grow/main.lua grow/start.sh grow/update.sh grow/limine-menu.sh grow/drive.lua grow/arch-packages grow/arch-rootstock docs/install-help.txt "$(DESTDIR)$(PREFIX)/lib/tamlinux/grow/"
	install -d "$(DESTDIR)$(PREFIX)/lib/tamlinux/grow/lua/tam_grow"
	install -m 644 grow/lua/tam_grow/*.lua "$(DESTDIR)$(PREFIX)/lib/tamlinux/grow/lua/tam_grow/"
	install -d "$(DESTDIR)$(PREFIX)/lib/tamlinux/grow/lua/tam_rootstock"
	install -m 644 grow/lua/tam_rootstock/*.lua "$(DESTDIR)$(PREFIX)/lib/tamlinux/grow/lua/tam_rootstock/"
	rm -rf "$(DESTDIR)$(DATADIR)" "$(DESTDIR)$(DOCDIR)/tldr"
	install -d "$(DESTDIR)$(DATADIR)" "$(DESTDIR)$(DOCDIR)"
	cp -R "$(BUILD)/install-guide/." "$(DESTDIR)$(DATADIR)/"
	if [ -d "$(DESTDIR)$(DATADIR)/tldr" ]; then mv "$(DESTDIR)$(DATADIR)/tldr" "$(DESTDIR)$(DOCDIR)/tldr"; fi
	install -d "$(DESTDIR)$(MANDIR)/man1"
	install -m 644 man/tam.1 "$(DESTDIR)$(MANDIR)/man1/tam.1"
	install -d "$(DESTDIR)$(BASHCOMPDIR)"
	install -m 644 completions/bash/tam "$(DESTDIR)$(BASHCOMPDIR)/tam"
endef

ifneq ($(or $(PREFIX_EXPLICIT),$(DESTDIR)),)
install: command
	+@$(RUN_SESSION) "tam-bud: install" $(MAKE) --no-print-directory _install-noninteractive

_install-noninteractive:
	@if [ -z "$(DESTDIR)" ]; then \
		resolved=$$(realpath -m "$(PREFIX)"); \
		if [ "$$resolved" = "/usr/local" ]; then \
			echo "install: refusing to install to /usr/local (use PREFIX=\$$HOME/.local or /usr)" >&2; \
			exit 1; \
		fi; \
	fi
	@$(RUN_STAGE) "Assemble install guide" $(ASSEMBLE_DEV) --output "$(BUILD)/install-guide"
	@$(RUN_STAGE) "Install tam-bud files" $(MAKE) --no-print-directory _install-layout
else
install: grow-guide
endif

_install-layout:
	$(INSTALL_FULL_LAYOUT)

uninstall:
	+@$(RUN_SESSION) "tam-bud: uninstall" $(MAKE) --no-print-directory _uninstall

_uninstall:
	@if [ -z "$(DESTDIR)" ]; then \
		resolved=$$(realpath -m "$(PREFIX)"); \
		if [ "$$resolved" = "/usr/local" ]; then \
			echo "uninstall: refusing to remove under /usr/local" >&2; \
			exit 1; \
		fi; \
	fi
	@$(RUN_STAGE) "Uninstall tam-bud" sh -c 'rm -f "$$1/tam" "$$1/tam-go" "$$1/tam-grow" "$$1/tam-wipe" "$$1/tam-man" "$$1/tam-info" "$$1/tam-tldr" "$$1/tam-archwiki" "$$2/profiles.json" "$$3/share/tamlinux/start/menu.json" "$$1/tam-upgrade" "$$5/man1/tam.1" "$$6/tam" && rm -rf "$$3/lib/tamlinux/grow" "$$4" "$$7/tldr"' _ \
		"$(DESTDIR)$(BINDIR)" "$(DESTDIR)$(WIPEDIR)" "$(DESTDIR)$(PREFIX)" "$(DESTDIR)$(DATADIR)" "$(DESTDIR)$(MANDIR)" "$(DESTDIR)$(BASHCOMPDIR)" "$(DESTDIR)$(DOCDIR)"

install-full: command
	@if [ -z "$(DESTDIR)" ]; then \
		resolved=$$(realpath -m "$(PREFIX)"); \
		if [ "$$resolved" = "/usr/local" ]; then \
			echo "install-full: refusing to install to /usr/local (use PREFIX=\$$HOME/.local or /usr)" >&2; \
			exit 1; \
		fi; \
	fi
	@test -n "$(TAM_ALOT_SRC)" || { echo "set TAM_ALOT_SRC to the tam-alot source directory" >&2; exit 1; }
	@$(MAKE) --no-print-directory check-clean-tree
	$(ASSEMBLE) --output "$(BUILD)/install-guide"
	$(INSTALL_FULL_LAYOUT)

uninstall-full: uninstall

clean:
	+@$(RUN_SESSION) "tam-bud: clean" $(MAKE) --no-print-directory _clean

_clean:
	@$(RUN_STAGE) "Remove build output" rm -rf $(BUILD)

# C contract fixtures must link the same core library as this build.
ifdef LIBTAM_PREFIX
export LIBTAM_TEST_PREFIX := $(LIBTAM_PREFIX)
endif
