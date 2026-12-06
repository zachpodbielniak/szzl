# SPDX-License-Identifier: AGPL-3.0-or-later
# szzl - Sound-Zone Zen Loader, a terminal music player written in Tallow.
#
#   make                 build build/release/szzl
#   make DEBUG=1         build build/debug/szzl (-O0 -g3)
#   make ASAN=1 UBSAN=1  with sanitizers
#   make tests           hermetic tests (tallow test blocks, the sandbox, docs checks)
#   make test-live       tests that need the network (Radio Browser)
#   make fuzz            tallow fuzz over every contract (part of make tests)
#   make verify          tallow verify: prove the simple contracts (needs z3 or cvc5)
#   make check-deps      what is missing, and the Fedora packages for it
#   make show-config     the effective configuration
#   make print-deps      Fedora packages to build and run szzl
#   make install         PREFIX=/usr/local DESTDIR=

include config.mk

.DEFAULT_GOAL := all
.PHONY: all tests test test-live fuzz verify check-deps fmt-check help

all: $(OUTDIR)/szzl

tests: test
test: $(TEST_BINS) $(OUTDIR)/szzl
	@echo "  TEST    tallow test blocks"
	$(Q)fail=0; for t in $(TEST_BINS); do \
		SZZL_CONFIG_DIR=$(abspath $(OUTDIR))/tests/cfg SZZL_DATA_DIR=$(abspath $(OUTDIR))/tests/data \
		SZZL_SOCKET=$(abspath $(OUTDIR))/tests/szzl.sock $$t -q || { echo "FAILED: $$t"; fail=1; }; \
	done; exit $$fail
	@echo "  TEST    the process sandbox and sandbox.enabled"
	$(Q)bash tests/support/sandbox-test.sh $(OUTDIR)/szzl
	@echo "  TEST    the AI flow against a fake ace-server"
	$(Q)bash tests/support/ai-test.sh $(OUTDIR)/szzl
	@echo "  TEST    docs, config reference and data"
	$(Q)bash tests/support/check-docs.sh
	@echo "  TEST    shellcheck"
	$(Q)shellcheck tests/support/*.sh
	$(Q)$(MAKE) --no-print-directory fuzz

# tallow fuzz over every root with a contract (rules.mk); the report of
# each is $(OUTDIR)/fuzz/<root>.log
fuzz: $(FUZZ_LOGS)
	@echo "  FUZZ    $(words $(FUZZ_LOGS)) roots passed (seed $(FUZZ_SEED), $(FUZZ_RUNS) runs per function)"

verify: $(YAMLGLIB_GIR) $(filter $(GENDIR)/%,$(TLW_SRCS)) | check-tallow
	$(Q)if ! command -v z3 >/dev/null && ! command -v cvc5 >/dev/null && [ -z "$$TALLOW_SMT" ]; then \
		echo "make verify needs an SMT solver: z3 (Fedora: z3) or cvc5 (Fedora: cvc5)" >&2; exit 1; fi
	$(Q)for f in $(VERIFY_SRCS); do \
		echo "  VERIFY  $$f"; \
		$(TALLOW) verify $(TALLOW_FLAGS) -I $(GENDIR) $$f | grep -E '^(verify|[a-z_]+):|FAILED|unknown ' || exit 1; \
	done

test-live: $(LIVE_BINS)
	$(Q)for t in $(LIVE_BINS); do $$t || exit 1; done

check-deps:
	@ok=1; \
	if [ -z "$(TALLOW_VERSION)" ]; then \
		echo "missing: tallow (install it, or build $(TALLOW_DIR) with 'make -C $(TALLOW_DIR)')"; ok=0; \
	elif [ "$$(printf '%s\n%s\n' "$(TALLOW_MIN)" "$(TALLOW_VERSION)" | sort -V | head -1)" != "$(TALLOW_MIN)" ]; then \
		echo "too old: tallow $(TALLOW_VERSION), szzl needs >= $(TALLOW_MIN)"; ok=0; \
	fi; \
	for p in $(DEPS_REQUIRED); do \
		pkg-config --exists $$p || { echo "missing: pkg-config $$p"; ok=0; }; \
	done; \
	if ! $(TALLOW_PKG_CONFIG) --exists tallow-rt-1.0 tallow-suet-1.0; then \
		echo "missing: pkg-config tallow-rt-1.0 tallow-suet-1.0 (install tallow, or build $(TALLOW_DIR) >= $(TALLOW_MIN); libtallow-suet needs libffi-devel and gobject-introspection-devel)"; ok=0; \
	fi; \
	command -v g-ir-scanner >/dev/null || { echo "missing: g-ir-scanner (gobject-introspection-devel)"; ok=0; }; \
	[ -f $(YAMLGLIB_DIR)/Makefile ] || { echo "missing: deps/yaml-glib (git submodule update --init)"; ok=0; }; \
	[ -f $(AIGLIB_DIR)/Makefile ] || { echo "missing: deps/ai-glib (git submodule update --init --recursive)"; ok=0; }; \
	for p in $(AIGLIB_DEPS); do \
		pkg-config --exists $$p || { echo "missing: pkg-config $$p (for ai-glib)"; ok=0; }; \
	done; \
	if [ $$ok = 1 ]; then echo "all dependencies found"; else \
		echo "Fedora packages: $(FEDORA_DEPS_TOOLS) $(FEDORA_DEPS_REQUIRED)"; exit 1; fi

fmt-check:
	$(Q)$(TALLOW) fmt --check $(filter-out $(GENDIR)/%,$(TLW_SRCS)) $(TEST_SRCS) $(wildcard tests/fuzz/*.tlw)

help:
	@sed -n '2,15p' Makefile | sed 's/^# \{0,1\}//'

include rules.mk
