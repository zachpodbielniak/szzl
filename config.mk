# SPDX-License-Identifier: AGPL-3.0-or-later
# config.mk - every build option of szzl (Sound-Zone Zen Loader).
#
# szzl is written in Tallow (.tlw): `tallow render` turns src/ into one C
# file and gcc builds it against libtallow-rt and the GObject libraries.

# ── Project ──────────────────────────────────────────────────────────
PROJECT_NAME  := szzl
VERSION_MAJOR := 0
VERSION_MINOR := 2
VERSION_MICRO := 25
VERSION       := $(VERSION_MAJOR).$(VERSION_MINOR).$(VERSION_MICRO)
# the plugin contract (Lua and Tallow plugins alike); bumped only by an
# incompatible plugin API change
PLUGIN_API_VERSION := 1

GIT_SHA   := $(shell git rev-parse --short HEAD 2>/dev/null || echo "unknown")
GIT_DIRTY := $(shell git diff --quiet 2>/dev/null || echo "-UNSTAGED")
VERSION_FULL := $(VERSION)-$(GIT_SHA)$(GIT_DIRTY)

# ── Install directories ──────────────────────────────────────────────
PREFIX     ?= /usr/local
BINDIR     ?= $(PREFIX)/bin
DATADIR    ?= $(PREFIX)/share
PKGDATADIR ?= $(DATADIR)/$(PROJECT_NAME)
DOCDIR     ?= $(DATADIR)/doc/$(PROJECT_NAME)
APPSDIR    ?= $(DATADIR)/applications
DESTDIR    ?=

# ── Build type ───────────────────────────────────────────────────────
DEBUG ?= 0
ASAN  ?= 0
UBSAN ?= 0
V     ?= 0

BUILDDIR := build
ifeq ($(DEBUG),1)
BUILD_TYPE := debug
else
BUILD_TYPE := release
endif
OUTDIR := $(BUILDDIR)/$(BUILD_TYPE)
GENDIR := $(OUTDIR)/gen
GIRDIR := $(BUILDDIR)/gir

ifeq ($(V),1)
Q :=
else
Q := @
endif

# ── Tallow toolchain ─────────────────────────────────────────────────
# szzl needs tallow >= TALLOW_MIN (0.36.0: tallow.extras.tui; 0.35.2: tallow fuzz on unit-carrying
# parameters, so szzl.core.units is fuzzed directly; 0.35.0: scaled units (ms, us, ns of s)
# with .to<U>(), unit-generic functions; 0.34.0: old() and quantifiers in
# contracts, sized and UTF-8 generation in tallow fuzz, --c-include for
# tallow dap; 0.33.1: == between optionals, contract
# clauses calling contracted functions, --c-include for `tallow fuzz FILE`;
# 0.32.1: units of measure on time and gains,
# szzl.core.units, and contracts for `tallow fuzz` / `tallow verify`, `make fuzz`;
# 0.25.1: restrict-gir, the -uninstalled.pc
# files, taking suet values apart, entry point signatures, @changes on a
# `::` signature; 0.25: take/replace of fields, assignable
# own params, @changes and a pure Buf; 0.24: the deferred sandbox; 0.23:
# libtallow-suet host bindings for Tallow plugins; 0.22: pure fn types, own
# params in pure code, the borrow checker, capabilities, `build -g`; 0.16:
# tallow.lua; 0.36.0: the terminal layer, tallow.extras.tui). An installed
# tallow is used when it is at least TALLOW_MIN; otherwise the source tree
# at TALLOW_DIR (built with `make -C $(TALLOW_DIR)`).
TALLOW_MIN := 0.36.0
TALLOW_DIR ?= ../tallow
TALLOW_ON_PATH := $(shell command -v tallow 2>/dev/null)
TALLOW_ON_PATH_OK := $(shell v=$$($(TALLOW_ON_PATH) --version 2>/dev/null | awk '{print $$2}'); \
	[ -n "$$v" ] && [ "$$(printf '%s\n' $(TALLOW_MIN) $$v | sort -V | head -1)" = "$(TALLOW_MIN)" ] && echo yes)
TALLOW ?= $(if $(TALLOW_ON_PATH_OK),$(TALLOW_ON_PATH),$(TALLOW_DIR)/build/release/tallow)
TALLOW_VERSION := $(shell $(TALLOW) --version 2>/dev/null | awk '{print $$2}')

# the runtime and libtallow-suet (the VM Tallow plugins run on), both
# through pkg-config: the installed packages when both exist, otherwise
# the source tree's tallow-rt-1.0-uninstalled.pc and
# tallow-suet-1.0-uninstalled.pc (tallow 0.25.1) in its build/release,
# which pkg-config prefers on PKG_CONFIG_PATH. They give the tree's
# headers, the shared libraries and an rpath to them (szzl, its tests and
# the smoke runs work from the tree without LD_LIBRARY_PATH).
# tallow-suet-1.0 Requires tallow-rt-1.0, so the shared libtallow-rt is
# linked and the process holds one copy of the runtime.
# A .pc file alone does not make an install: a stale one (an older
# version, or one whose headers were removed, as an OS image can ship)
# would win over a working tree, so the installed packages count only
# when they are at least TALLOW_MIN and tallow-rt.h is where they say.
TALLOW_PC_DIR := $(abspath $(TALLOW_DIR)/build/release)
TALLOW_PC_OK := $(shell pkg-config --atleast-version=$(TALLOW_MIN) tallow-rt-1.0 tallow-suet-1.0 && \
	test -f "$$(pkg-config --variable=includedir tallow-rt-1.0)/tallow-rt.h" && echo yes)
ifeq ($(TALLOW_PC_OK),yes)
TALLOW_INSTALLED := yes
TALLOW_PKG_CONFIG := pkg-config
else
TALLOW_INSTALLED := no
TALLOW_PKG_CONFIG := PKG_CONFIG_PATH=$(TALLOW_PC_DIR)$${PKG_CONFIG_PATH:+:$$PKG_CONFIG_PATH} pkg-config
endif
TALLOW_RT_CFLAGS := $(shell $(TALLOW_PKG_CONFIG) --cflags tallow-rt-1.0 tallow-suet-1.0 2>/dev/null)
TALLOW_RT_LIBS   := $(shell $(TALLOW_PKG_CONFIG) --libs tallow-rt-1.0 tallow-suet-1.0 2>/dev/null)

# yaml-glib is the deps/yaml-glib submodule, never a system copy: its GIR
# (build/gir/YamlGlib-1.0.gir), its headers and its static library come
# from the same commit, so what tallow checks is what szzl runs. ai-glib's
# shared library carries and exports a yaml-glib of its own; the archive is
# linked whole and before ai-glib (LDLIBS), so every yaml_* symbol in the
# process resolves to this copy and each GType is registered once.
YAMLGLIB_DIR := deps/yaml-glib
YAMLGLIB_OUT := $(abspath $(YAMLGLIB_DIR))/build/release
YAMLGLIB_LIB := $(YAMLGLIB_OUT)/libyaml-glib-1.0.a
YAMLGLIB_GIR := $(GIRDIR)/YamlGlib-1.0.gir
# the sources both are built from (yaml-version.h is generated there)
YAMLGLIB_SRCS := $(filter-out %/yaml-version.h,$(wildcard $(YAMLGLIB_DIR)/src/*.[ch]))
# the packages yaml-glib's headers and library need
YAMLGLIB_DEPS := yaml-0.1 json-glib-1.0 gio-2.0
YAMLGLIB_CFLAGS := -I$(abspath $(YAMLGLIB_DIR))/src $(shell pkg-config --cflags $(YAMLGLIB_DEPS) 2>/dev/null)
YAMLGLIB_LIBS := -Wl,--whole-archive $(YAMLGLIB_LIB) -Wl,--no-whole-archive \
	$(shell pkg-config --libs $(YAMLGLIB_DEPS) 2>/dev/null)
# a yaml-glib-1.0 package naming the submodule, for `tallow fuzz`, which
# finds libraries through the modules' `uses pkg` lines (rules.mk)
YAMLGLIB_PC_DIR := $(abspath build/pkgconfig)
YAMLGLIB_PC := $(YAMLGLIB_PC_DIR)/yaml-glib-1.0.pc
export TALLOW_GIR_PATH := $(abspath $(GIRDIR))

# ai-glib (the AI layer: local music generation through AiAcestepClient,
# src/c/szzl-ai.h) is the deps/ai-glib submodule, built into its own
# build/release as a shared library and linked with an rpath to it: an
# installed ai-glib-1.0 is used instead when pkg-config finds one at least
# AIGLIB_MIN with all its own requirements. Its onnxruntime speaker
# embedder is left out (szzl needs none of ai-glib's voice parts).
AIGLIB_MIN := 0.18.0
AIGLIB_DIR := deps/ai-glib
AIGLIB_OUT := $(abspath $(AIGLIB_DIR))/build/release
AIGLIB_PC_OK := $(shell pkg-config --atleast-version=$(AIGLIB_MIN) ai-glib-1.0 2>/dev/null && \
	pkg-config --cflags --libs ai-glib-1.0 >/dev/null 2>&1 && echo yes)
# the packages ai-glib's headers and library need
AIGLIB_DEPS := libxml-2.0 libdex-1 gstreamer-app-1.0
ifeq ($(AIGLIB_PC_OK),yes)
AIGLIB_INSTALLED := yes
AIGLIB_LIB :=
AIGLIB_CFLAGS := $(shell pkg-config --cflags ai-glib-1.0)
AIGLIB_LIBS := $(shell pkg-config --libs ai-glib-1.0)
else
AIGLIB_INSTALLED := no
AIGLIB_LIB := $(AIGLIB_OUT)/libai-glib-1.0.so
AIGLIB_CFLAGS := -I$(abspath $(AIGLIB_DIR))/src -I$(AIGLIB_OUT) $(shell pkg-config --cflags $(AIGLIB_DEPS) 2>/dev/null)
AIGLIB_LIBS := -L$(AIGLIB_OUT) -lai-glib-1.0 -Wl,-rpath,$(AIGLIB_OUT) $(shell pkg-config --libs $(AIGLIB_DEPS) 2>/dev/null)
endif

TALLOW_FLAGS := -I src
# DEBUG builds render with -g: #line directives point gdb at the .tlw lines
ifeq ($(DEBUG),1)
TALLOW_RENDER_FLAGS := -g
else
TALLOW_RENDER_FLAGS :=
endif

# ── Compiler ─────────────────────────────────────────────────────────
CC       := gcc
CSTD     := -std=gnu89
WARNINGS := -Wall -Wextra -Wformat=2 -Wshadow

ifeq ($(DEBUG),1)
OPT := -O0 -g3
else
OPT := -O2 -g
endif
SAN :=
ifeq ($(ASAN),1)
SAN += -fsanitize=address -fno-omit-frame-pointer
endif
ifeq ($(UBSAN),1)
SAN += -fsanitize=undefined
endif

DEPS_REQUIRED := glib-2.0 gobject-2.0 gio-2.0 gio-unix-2.0 json-glib-1.0 libsoup-3.0 \
	gstreamer-1.0 yaml-0.1 luajit
CFLAGS_DEPS  := $(shell pkg-config --cflags $(DEPS_REQUIRED) 2>/dev/null)
LDFLAGS_DEPS := $(shell pkg-config --libs $(DEPS_REQUIRED) 2>/dev/null)

CFLAGS  := $(CSTD) $(WARNINGS) $(OPT) $(SAN) -Isrc/c $(YAMLGLIB_CFLAGS) $(TALLOW_RT_CFLAGS) $(CFLAGS_DEPS) $(AIGLIB_CFLAGS) -DG_LOG_DOMAIN=\"szzl\"
LDFLAGS := $(SAN)
LDLIBS  := $(YAMLGLIB_LIBS) $(TALLOW_RT_LIBS) $(LDFLAGS_DEPS) $(AIGLIB_LIBS) -lm

# ── Sources ──────────────────────────────────────────────────────────
TLW_SRCS    := $(shell find src -name '*.tlw' 2>/dev/null) $(GENDIR)/szzl/core/build_info.tlw \
	$(GENDIR)/szzl/plugin/suet/api_source.tlw
# the C helpers the generated C includes (a change rebuilds the binaries)
C_HELPERS   := $(wildcard src/c/*.h)
TEST_SRCS   := $(shell find tests -name '*.tlw' -not -path 'tests/live/*' -not -path 'tests/fixtures/*' \
	-not -path 'tests/fuzz/*' 2>/dev/null)
LIVE_SRCS   := $(shell find tests/live -name '*.tlw' 2>/dev/null)
TEST_BINS   := $(patsubst tests/%.tlw,$(OUTDIR)/tests/%,$(TEST_SRCS))
LIVE_BINS   := $(patsubst tests/%.tlw,$(OUTDIR)/tests/%,$(LIVE_SRCS))
# ── Contracts: tallow fuzz and tallow verify ─────────────────────────
# every source with a contract (requires/ensures/invariant/decreases)
# and every property in tests/fuzz is a `tallow fuzz` root: its
# contracted functions get generated inputs (FUZZ_RUNS per function,
# seed FUZZ_SEED, so a run is repeatable) and the run-time checks judge
# them. `make fuzz` runs them all (one target per root, so make -j runs
# them side by side); `make tests` runs it too. FUZZ_SEED=random for a
# fresh seed, FUZZ_RUNS=2000 for a longer hunt.
FUZZ_SEED   ?= 20261113
FUZZ_RUNS   ?= 200
FUZZ_PROPS  := $(filter-out tests/fuzz/fuzz_support.tlw,$(wildcard tests/fuzz/*.tlw))
FUZZ_SRCS   := $(shell grep -lE '^[[:space:]]+(requires|ensures|invariant|decreases) ' $$(find src -name '*.tlw') 2>/dev/null) \
	$(FUZZ_PROPS)
FUZZ_LOGS   := $(patsubst %.tlw,$(OUTDIR)/fuzz/%.log,$(FUZZ_SRCS))
# the functions `tallow verify` proves with an SMT solver (z3, else cvc5);
# `make verify`, opt-in: a solver is not a build dependency
VERIFY_SRCS := src/szzl/core/units.tlw src/szzl/core/uri.tlw src/szzl/core/json.tlw src/szzl/library/queue.tlw src/szzl/ui/state.tlw \
	src/szzl/ui/controller.tlw
THEMES      := $(wildcard data/themes/*.yaml)
EX_PLUGINS  := $(wildcard plugins/examples/*.lua plugins/examples/*.tlw)
# the `szzl` module Tallow plugins import (registered with libtallow-suet)
PLUGIN_API_TLW := data/plugin-api/szzl.tlw

# ── Fedora packages (reported, never installed by the build) ─────────
FEDORA_DEPS_TOOLS    := gcc make pkgconf-pkg-config git gobject-introspection-devel ShellCheck
FEDORA_DEPS_REQUIRED := glib2-devel json-glib-devel libsoup3-devel gstreamer1-devel \
	gstreamer1-plugins-base-devel luajit-devel libyaml-devel libffi-devel \
	gobject-introspection-devel libxml2-devel libdex-devel
FEDORA_DEPS_RUNTIME  := gstreamer1-plugins-base gstreamer1-plugins-good \
	gstreamer1-plugins-bad-free gstreamer1-plugin-libav

.PHONY: show-config print-deps
show-config:
	@echo "szzl $(VERSION_FULL) (plugin API $(PLUGIN_API_VERSION))"
	@echo "BUILD_TYPE:  $(BUILD_TYPE)  (DEBUG=$(DEBUG) ASAN=$(ASAN) UBSAN=$(UBSAN))"
	@echo "OUTDIR:      $(OUTDIR)"
	@echo "PREFIX:      $(PREFIX)"
	@echo "TALLOW:      $(TALLOW) ($(TALLOW_VERSION), need >= $(TALLOW_MIN))"
	@echo "TALLOW_RT:   $(TALLOW_RT_LIBS) (installed: $(TALLOW_INSTALLED))"
	@echo "GIR path:    $(TALLOW_GIR_PATH)"
	@echo "DEPS:        $(DEPS_REQUIRED)"
	@echo "YAML_GLIB:   $(YAMLGLIB_LIB) (static)"
	@echo "AI_GLIB:$(if $(filter yes,$(AIGLIB_INSTALLED)),installed ai-glib-1.0,$(AIGLIB_DIR) (built into $(AIGLIB_OUT)))"

print-deps:
	@echo "Fedora build tools: $(FEDORA_DEPS_TOOLS)"
	@echo "Fedora libraries:   $(FEDORA_DEPS_REQUIRED)"
	@echo "Fedora runtime:     $(FEDORA_DEPS_RUNTIME)"
