# SPDX-License-Identifier: AGPL-3.0-or-later
# config.mk - every build option of szzl (Sound-Zone Zen Loader).
#
# szzl is written in Tallow (.tlw): `tallow render` turns src/ into one C
# file and gcc builds it against libtallow-rt and the GObject libraries.

# ── Project ──────────────────────────────────────────────────────────
PROJECT_NAME  := szzl
VERSION_MAJOR := 0
VERSION_MINOR := 1
VERSION_MICRO := 0
VERSION       := $(VERSION_MAJOR).$(VERSION_MINOR).$(VERSION_MICRO)
# the Lua plugin contract; bumped only by an incompatible plugin API change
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
# szzl needs tallow >= TALLOW_MIN (0.22: pure fn types, own params in pure
# code, the borrow checker, capabilities, `build -g`; 0.16: tallow.lua).
# An installed tallow is used when present; otherwise the source tree at
# TALLOW_DIR (built with `make -C $(TALLOW_DIR)`).
TALLOW_MIN := 0.22.0
TALLOW_DIR ?= ../tallow
TALLOW ?= $(shell command -v tallow 2>/dev/null || echo $(TALLOW_DIR)/build/release/tallow)
TALLOW_VERSION := $(shell $(TALLOW) --version 2>/dev/null | awk '{print $$2}')

# the runtime: pkg-config when installed, the source tree otherwise
ifeq ($(shell pkg-config --exists tallow-rt-1.0 && echo yes),yes)
TALLOW_RT_CFLAGS := $(shell pkg-config --cflags tallow-rt-1.0)
TALLOW_RT_LIBS   := $(shell pkg-config --libs tallow-rt-1.0)
else
TALLOW_RT_CFLAGS := -I$(TALLOW_DIR)/src/runtime
TALLOW_RT_LIBS   := $(TALLOW_DIR)/build/release/libtallow-rt-1.0.a -lm
endif

# yaml-glib ships no GIR, so build/gir/YamlGlib-1.0.gir is generated from
# the deps/yaml-glib submodule; the program links the system library.
YAMLGLIB_DIR := deps/yaml-glib
YAMLGLIB_GIR := $(GIRDIR)/YamlGlib-1.0.gir
export TALLOW_GIR_PATH := $(abspath $(GIRDIR))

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
	gstreamer-1.0 yaml-glib-1.0 luajit
CFLAGS_DEPS  := $(shell pkg-config --cflags $(DEPS_REQUIRED) 2>/dev/null)
LDFLAGS_DEPS := $(shell pkg-config --libs $(DEPS_REQUIRED) 2>/dev/null)

CFLAGS  := $(CSTD) $(WARNINGS) $(OPT) $(SAN) -Isrc/c $(TALLOW_RT_CFLAGS) $(CFLAGS_DEPS) -DG_LOG_DOMAIN=\"szzl\"
LDFLAGS := $(SAN)
LDLIBS  := $(TALLOW_RT_LIBS) $(LDFLAGS_DEPS) -lm

# ── Sources ──────────────────────────────────────────────────────────
TLW_SRCS    := $(shell find src -name '*.tlw' 2>/dev/null) $(GENDIR)/szzl/core/build_info.tlw
TEST_SRCS   := $(shell find tests -name '*.tlw' -not -path 'tests/live/*' 2>/dev/null)
LIVE_SRCS   := $(shell find tests/live -name '*.tlw' 2>/dev/null)
TEST_BINS   := $(patsubst tests/%.tlw,$(OUTDIR)/tests/%,$(TEST_SRCS))
LIVE_BINS   := $(patsubst tests/%.tlw,$(OUTDIR)/tests/%,$(LIVE_SRCS))
THEMES      := $(wildcard data/themes/*.yaml)
EX_PLUGINS  := $(wildcard plugins/examples/*.lua)

# ── Fedora packages (reported, never installed by the build) ─────────
FEDORA_DEPS_TOOLS    := gcc make pkgconf-pkg-config git gobject-introspection-devel ShellCheck
FEDORA_DEPS_REQUIRED := glib2-devel json-glib-devel libsoup3-devel gstreamer1-devel \
	gstreamer1-plugins-base-devel luajit-devel libyaml-devel
FEDORA_DEPS_RUNTIME  := gstreamer1-plugins-base gstreamer1-plugins-good \
	gstreamer1-plugins-bad-free gstreamer1-plugin-libav

.PHONY: show-config print-deps
show-config:
	@echo "szzl $(VERSION_FULL) (plugin API $(PLUGIN_API_VERSION))"
	@echo "BUILD_TYPE:  $(BUILD_TYPE)  (DEBUG=$(DEBUG) ASAN=$(ASAN) UBSAN=$(UBSAN))"
	@echo "OUTDIR:      $(OUTDIR)"
	@echo "PREFIX:      $(PREFIX)"
	@echo "TALLOW:      $(TALLOW) ($(TALLOW_VERSION), need >= $(TALLOW_MIN))"
	@echo "TALLOW_RT:   $(TALLOW_RT_LIBS)"
	@echo "GIR path:    $(TALLOW_GIR_PATH)"
	@echo "DEPS:        $(DEPS_REQUIRED)"

print-deps:
	@echo "Fedora build tools: $(FEDORA_DEPS_TOOLS)"
	@echo "Fedora libraries:   $(FEDORA_DEPS_REQUIRED)"
	@echo "Fedora runtime:     $(FEDORA_DEPS_RUNTIME)"
