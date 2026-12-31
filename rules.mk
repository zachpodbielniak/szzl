# SPDX-License-Identifier: AGPL-3.0-or-later
# rules.mk - how each artifact is made. Options live in config.mk,
# the targets people type in Makefile.

# ── Generated sources ────────────────────────────────────────────────
# build facts (version, data dirs) as a Tallow module, rewritten only when
# they change so the C is not re-rendered on every make
$(GENDIR)/szzl/core/build_info.tlw: src/szzl/core/build_info.tlw.in config.mk FORCE
	@mkdir -p $(dir $@)
	$(Q)sed -e 's|@VERSION@|$(VERSION)|g' \
		-e 's|@VERSION_FULL@|$(VERSION_FULL)|g' \
		-e 's|@PLUGIN_API_VERSION@|$(PLUGIN_API_VERSION)|g' \
		-e 's|@PKGDATADIR@|$(PKGDATADIR)|g' \
		-e 's|@SRCDATADIR@|$(abspath data)|g' \
		-e 's|@SRCPLUGINDIR@|$(abspath plugins/examples)|g' \
		$< > $@.tmp
	$(Q)if cmp -s $@.tmp $@; then rm -f $@.tmp; else mv $@.tmp $@; fi

# the plugin API module of Tallow plugins (data/plugin-api/szzl.tlw) as a
# string szzl registers with libtallow-suet: one Tallow string literal
# with \ " $ escaped and tabs and newlines as escapes
$(GENDIR)/szzl/plugin/suet/api_source.tlw: $(PLUGIN_API_TLW) rules.mk
	@mkdir -p $(dir $@)
	$(Q){ printf '/* SPDX-License-Identifier: AGPL-3.0-or-later */\n'; \
		printf '/* generated from %s by rules.mk: the module Tallow plugins import */\n' '$<'; \
		printf 'module szzl.plugin.suet.api_source;\n\n'; \
		printf '/* the source of the szzl module */\npure source :: () -> own str\nsource() = "'; \
		awk '{ gsub(/\\/, "\\\\"); gsub(/"/, "\\\""); gsub(/\$$/, "\\$$"); gsub(/\t/, "\\t"); printf "%s\\n", $$0 }' $<; \
		printf '".dup()\n'; } > $@.tmp
	$(Q)if cmp -s $@.tmp $@; then rm -f $@.tmp; else mv $@.tmp $@; fi

# yaml-glib from the submodule: the static library szzl links and the GIR
# tallow reads, made by one sub-make (a grouped target, so make -j never
# runs two in the same tree). DEBUG and the sanitizers are turned off for
# it: both always come from the submodule's build/release. The touch keeps
# them newer than the sources when the sub-make had nothing to do.
$(YAMLGLIB_LIB) $(YAMLGLIB_GIR) &: $(YAMLGLIB_SRCS) | $(YAMLGLIB_DIR)/Makefile
	@mkdir -p $(GIRDIR)
	@echo "  YAML-GLIB $(YAMLGLIB_LIB)"
	$(Q)$(MAKE) -s -C $(YAMLGLIB_DIR) DEBUG=0 ASAN=0 UBSAN=0 BUILD_GIR=1 lib gir >/dev/null
	$(Q)cp $(YAMLGLIB_OUT)/YamlGlib-1.0.gir $(YAMLGLIB_GIR)
	$(Q)touch $(YAMLGLIB_LIB) $(YAMLGLIB_GIR)

# the yaml-glib-1.0 package of the submodule (config.mk, YAMLGLIB_PC)
$(YAMLGLIB_PC): config.mk rules.mk
	@mkdir -p $(dir $@)
	$(Q)printf '%s\n' 'Name: yaml-glib' 'Description: the deps/yaml-glib submodule, static' \
		"Version: $$(awk '/^VERSION_(MAJOR|MINOR|MICRO) :=/ { v = v s $$3; s = "." } END { print v }' $(YAMLGLIB_DIR)/config.mk)" \
		'Requires: glib-2.0 gobject-2.0 $(YAMLGLIB_DEPS)' \
		'Libs: $(YAMLGLIB_LIB)' 'Cflags: -I$(abspath $(YAMLGLIB_DIR))/src' > $@

$(YAMLGLIB_DIR)/Makefile:
	@echo "deps/yaml-glib is missing: run 'git submodule update --init'" >&2
	@exit 1

# ai-glib's shared library, from the submodule (with its own submodules);
# nothing when an installed ai-glib-1.0 is used (config.mk)
ifneq ($(AIGLIB_LIB),)
$(AIGLIB_LIB): | $(AIGLIB_DIR)/Makefile
	@echo "  AI-GLIB $@"
	$(Q)$(MAKE) -s -C $(AIGLIB_DIR) HAVE_ONNXRUNTIME=0 build/release/config.h build/release/ai-version.h shared >/dev/null
endif

$(AIGLIB_DIR)/Makefile:
	@echo "deps/ai-glib is missing: run 'git submodule update --init --recursive'" >&2
	@exit 1

# ── Program ──────────────────────────────────────────────────────────
# the sources use what tallow TALLOW_MIN brought (pure state threading,
# the borrow checker, capabilities): an older tallow stops here with the
# reason instead of a page of diagnostics
.PHONY: check-tallow
check-tallow:
	@if [ -z "$(TALLOW_VERSION)" ]; then \
		echo "szzl: no tallow at $(TALLOW) (build $(TALLOW_DIR), or set TALLOW_DIR or TALLOW)" >&2; exit 1; \
	elif [ "$$(printf '%s\n%s\n' "$(TALLOW_MIN)" "$(TALLOW_VERSION)" | sort -V | head -1)" != "$(TALLOW_MIN)" ]; then \
		echo "szzl: tallow $(TALLOW_VERSION) is too old, szzl needs >= $(TALLOW_MIN)" >&2; exit 1; \
	fi

# TALLOW_RENDER_FLAGS is -g in DEBUG builds: #line directives map the C
# back to the .tlw sources for gdb and `tallow dap`
$(OUTDIR)/szzl.c: $(TLW_SRCS) $(YAMLGLIB_GIR) | check-tallow
	@mkdir -p $(dir $@)
	@echo "  TALLOW  $@"
	$(Q)$(TALLOW) render $(TALLOW_RENDER_FLAGS) $(TALLOW_FLAGS) -I $(GENDIR) src/main.tlw -o $@

$(OUTDIR)/szzl: $(OUTDIR)/szzl.c $(C_HELPERS) $(YAMLGLIB_LIB) $(AIGLIB_LIB)
	@echo "  CC      $@"
	$(Q)$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS) $(LDLIBS)

# ── Tests ────────────────────────────────────────────────────────────
# each tests/**/NAME.tlw renders with its test blocks and a GTest main
# (tallow render --test) and builds with the program's own flags, so the
# helpers in src/c and every pkg-config package are there
$(OUTDIR)/tests/%.c: tests/%.tlw $(filter-out src/main.tlw,$(TLW_SRCS)) $(YAMLGLIB_GIR) | check-tallow
	@mkdir -p $(dir $@)
	@echo "  TALLOW  $@"
	$(Q)$(TALLOW) render --test $(TALLOW_RENDER_FLAGS) $(TALLOW_FLAGS) -I $(GENDIR) $< -o $@

$(OUTDIR)/tests/%: $(OUTDIR)/tests/%.c $(C_HELPERS) $(YAMLGLIB_LIB) $(AIGLIB_LIB)
	@echo "  CC      $@"
	$(Q)$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS) $(LDLIBS)

# ── Fuzzing ──────────────────────────────────────────────────────────
# `tallow fuzz ROOT` builds a harness from ROOT and what it imports
# through the `tallow run` cache. The C helpers' directory reaches gcc
# through --c-include (tallow 0.32.3); the packages come from the
# modules' own `uses pkg` lines (src/szzl/plugin/suet/host.tlw,
# src/szzl/config/yaml.tlw), and from tallow's source tree pkg-config
# finds libtallow-suet through PKG_CONFIG_PATH. A failure prints the
# shrunk counterexample and the command that reproduces it (with the
# same --c-include); the log is written only when the root passed, so
# make runs a failed root again.
FUZZ_C_FLAGS := --c-include $(abspath src/c)
# yaml-glib-1.0 is the submodule's here too, never a system one
FUZZ_PC_DIRS := $(YAMLGLIB_PC_DIR)$(if $(filter no,$(TALLOW_INSTALLED)),:$(TALLOW_PC_DIR))
FUZZ_ENV := PKG_CONFIG_PATH=$(FUZZ_PC_DIRS)$${PKG_CONFIG_PATH:+:$$PKG_CONFIG_PATH}
FUZZ_SEED_FLAG := $(if $(filter random,$(FUZZ_SEED)),,--seed $(FUZZ_SEED))

$(OUTDIR)/fuzz/%.log: %.tlw $(filter-out src/main.tlw,$(TLW_SRCS)) $(wildcard tests/fuzz/*.tlw) $(C_HELPERS) \
		$(YAMLGLIB_GIR) $(YAMLGLIB_LIB) $(YAMLGLIB_PC) | check-tallow
	@mkdir -p $(dir $@)
	@echo "  FUZZ   $<"
	$(Q)if $(FUZZ_ENV) $(TALLOW) fuzz $(FUZZ_SEED_FLAG) --runs $(FUZZ_RUNS) $(FUZZ_C_FLAGS) $(TALLOW_FLAGS) -I $(GENDIR) -I tests/fuzz \
		$< > $@.out 2>&1; then mv $@.out $@; else cat $@.out; exit 1; fi

# ── Install ──────────────────────────────────────────────────────────
.PHONY: install uninstall clean clean-all FORCE
install: $(OUTDIR)/szzl
	install -Dm755 $(OUTDIR)/szzl $(DESTDIR)$(BINDIR)/szzl
	install -d $(DESTDIR)$(PKGDATADIR)/themes $(DESTDIR)$(PKGDATADIR)/plugins
	install -m644 $(THEMES) $(DESTDIR)$(PKGDATADIR)/themes/
	install -m644 $(EX_PLUGINS) $(DESTDIR)$(PKGDATADIR)/plugins/
	install -Dm644 $(PLUGIN_API_TLW) $(DESTDIR)$(PKGDATADIR)/plugin-api/szzl.tlw
	install -Dm644 data/config.example.yaml $(DESTDIR)$(PKGDATADIR)/config.example.yaml
	install -Dm644 data/szzl.desktop $(DESTDIR)$(APPSDIR)/szzl.desktop

uninstall:
	rm -f $(DESTDIR)$(BINDIR)/szzl $(DESTDIR)$(APPSDIR)/szzl.desktop
	rm -f $(addprefix $(DESTDIR)$(PKGDATADIR)/themes/,$(notdir $(THEMES)))
	rm -f $(addprefix $(DESTDIR)$(PKGDATADIR)/plugins/,$(notdir $(EX_PLUGINS)))
	rm -f $(DESTDIR)$(PKGDATADIR)/config.example.yaml $(DESTDIR)$(PKGDATADIR)/plugin-api/szzl.tlw
	-rmdir $(DESTDIR)$(PKGDATADIR)/themes $(DESTDIR)$(PKGDATADIR)/plugins $(DESTDIR)$(PKGDATADIR)/plugin-api \
		$(DESTDIR)$(PKGDATADIR)

# clean removes this build type's outputs; clean-all every build type and
# the generated GIR
clean:
	rm -rf -- build/$(BUILD_TYPE)

clean-all:
	rm -rf -- build

FORCE:
