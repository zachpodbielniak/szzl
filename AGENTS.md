# szzl — notes for coding agents

szzl (**Sound-Zone Zen Loader**) is a terminal music player for local files, internet radio (Radio Browser, ICY titles) and streams, with YAML configuration, colour themes (Catppuccin Mocha by default), a spectrum visualizer, an equalizer, Lua (LuaJIT) and Tallow (suet) plugins, a JSON control socket and MPRIS. It is written in **Tallow** (`../tallow`): `tallow render` turns `src/` into one C file that gcc builds against libtallow-rt, GStreamer, libsoup, json-glib, yaml-glib, LuaJIT, libtallow-suet (the VM Tallow plugins run on) and ai-glib (`deps/ai-glib`, local AI music). Docs are org-mode in `docs/`; start at `docs/00_index.org`.

## Build

```bash
git submodule update --init --recursive   # deps/yaml-glib (GIR generated, static library linked; never the system copy), deps/ai-glib (built and linked)
make                             # build/release/szzl
make DEBUG=1                     # build/debug/szzl, rendered with -g: gdb and tallow dap on .tlw lines
make DEBUG=1 ASAN=1 UBSAN=1      # the same with sanitizers
make tests                       # hermetic tests + docs checks + shellcheck + make fuzz (must pass)
make fuzz                        # tallow fuzz over every contract and tests/fuzz property (FUZZ_SEED, FUZZ_RUNS)
make verify                      # tallow verify: prove the integer contracts (needs z3 or cvc5)
make test-live                   # tests that need the network (Radio Browser)
make show-config                 # effective configuration, tallow in use
make check-deps                  # what is missing (never installs anything)
make print-deps                  # Fedora packages to build and run
make install PREFIX=/usr/local   # DESTDIR honoured; make uninstall
```

szzl needs tallow >= `TALLOW_MIN` (config.mk; 0.36.0: the terminal layer is tallow's `tallow.extras.tui` (term, screen, text, input), shared with smokepoint, and an older installed tallow is passed over for `TALLOW_DIR`'s; 0.35.2: `tallow fuzz` on unit-carrying parameters; 0.35.0: scaled units with `.to<U>()` and unit-generic functions; 0.34.0: `old()` and quantifiers in contracts, sized and UTF-8 `tallow fuzz`, `--c-include` for `tallow dap`; 0.33.1: `==` between optionals, contract clauses that call contracted functions, `--c-include` for `tallow fuzz FILE`; 0.32.1: qualified variants through an alias, units of measure (0.30) on time and gains, `szzl.core.units`; contracts for `tallow fuzz` / `tallow verify`; 0.25.1: `restrict-gir`, the `-uninstalled.pc` files, `tallow_suet_value_get_child`, `tallow_suet_get_function_signature`, `@changes` before a `::` signature; 0.25.0: `take`/`replace` of a field, assignable `own` parameters, `@changes` and a pure `Buf`; 0.24: the deferred sandbox; 0.23: libtallow-suet host bindings for Tallow plugins; 0.22: `pure` with `own` state threading and pure fn types, the borrow checker, capabilities, `tallow render -g`; 0.16 brought `tallow.lua`, `inline lua in` and `@lua`). An installed `tallow` is used when on PATH, otherwise `$(TALLOW_DIR)/build/release/tallow` (default `../tallow`; from a worktree under `trees/` pass `TALLOW_DIR=` the real path). Without installed `tallow-rt-1.0`/`tallow-suet-1.0` pkg-config packages, `PKG_CONFIG_PATH` points at the tree's `build/release` and its `*-uninstalled.pc` files link the tree's shared libraries with an rpath (docs/development/building.org).

## Code Style

- Tallow sources (`.tlw`): TAB indentation (4 wide), `/* */` comments only, `snake_case` functions and variables, `PascalCase` types, `UPPER_CASE` constants; explicit `own`/`borrow` on pointer-crossing signatures; every public function has a `name :: Type -> ...` signature and a comment; every file starts with the SPDX line `AGPL-3.0-or-later` and a header comment saying what the module is for.
- Module path = file path: `module szzl.player.engine;` lives in `src/szzl/player/engine.tlw`. Only `src/main.tlw` sits at the root of `src/`.
- Units of measure (`szzl.core.units`): times carry their scale (`i64<ms>` positions and durations, `i64<us>` the monotonic clock and deadlines, `i64<ns>` GStreamer's clock, `i64<s>` seek steps and timeouts, `f64<s>` the visualizer's step) and EQ gains are `f64<dB>`; `ms`, `us` and `ns` are scaled units of `s` (tallow 0.35), so a scale changes only explicitly, never by a bare `* 1000`: `x.to<U>()` where that is exact (going up, `5<s>.to<ms>()`, or a float, `(d as f64<us>).to<s>()`), the module's truncating functions where an integer goes down a scale (`s_of_ms`, `ms_of_us`, `s_of_us`, `ms_of_ns`; tallow refuses an inexact integer `.to`, E1115) and `ms_of_fs` / `ms_of_text` for rounded fractional seconds; helpers over any unit are unit-generic (`fn clamp<unit u>(v: f64<u>, ...)`), not stripped and re-added. Units are stripped (`x as i64`) only where a number leaves for C, GIR, a string or a map, and added (`n as i64<ms>`) where one comes in; the plugin API (`data/plugin-api/szzl.tlw`, the Lua tables, the IPC JSON) stays plain numbers.
- C (`src/c/*.h`): gnu89, gcc, `/* */` only, GLib style, GTK-Doc comments; these headers exist only for what Tallow cannot express yet (see `docs/development/tallow-gaps.org`). Zero warnings in the generated C and in the helpers; fix code, never flags.
- Lua (`plugins/examples/*.lua`): 1 tab indentation, SPDX header, a `-- szzl: permissions = ...` line when a plugin needs more than the default sandbox.
- Tallow plugins (`plugins/examples/*-tlw.tlw`, `tests/fixtures/tallow/`): the Tallow style above, a `/* szzl: permissions = ... */` line when needed; pure `manifest`/`visualize`/`search` and reducers; check with `tallow check -I data/plugin-api FILE`. szzl checks each entry point's signature at load (`SH.signature_problem`); a plugin with a wrong one does not load.
- Data: YAML (config, themes, playlists, favourites, trust). Docs: org-mode, no hard-wrapped prose.

## Key Files

- `src/main.tlw` — command line, config load, run the TUI / daemon / a subcommand
- `src/szzl/core/` — `app` (the App object and shared operations), `commands` (registry), `builtin` (every built-in command), `events`, `run` (startup and main loop), `sandbox` (the pure sandbox decision and its status), `json` (pure JSON), `uri` (pure percent-encoding, file URIs), `paths`, `log`, `build_info.tlw.in`
- `src/szzl/config/` — `schema` (every key: type, default, doc), `config` (layers and typed getters), `yaml` (YamlGlib GIR, flattening)
- `src/szzl/player/` — `engine` (playbin3 + EQ + spectrum), `eq` (presets), `tags` (bus messages), `tap` (a spectrum of MPD's fifo output)
- `src/szzl/library/`, `src/szzl/playlist/` — tracks, queue rules, directory scan; M3U, PLS, YAML playlists
- `src/szzl/radio/` — Radio Browser client and stations/favourites
- `src/szzl/ui/` — `term`, `screen`, `input`, `text`, `keymap`, `state`, `views`, `render`, `controller`, `widgets/`, `overlays/`, `vis/` (the visualizers and their pure motion, `VIS.step` over `app.visfx`); the keymap takes key sequences (`"C-a f"`: a prefix held in `UiState.pending`, `CTL.pending_after`); the MPD (`C-x M m`) and AI flow (`C-a f`) panels are overlays; a waiting prefix draws the which-key popup (`OV.which_key`); `minibuffer` is the emacs-style file prompt (`ui.find`: `C-x C-f`, `C-x C-s`)
- `src/szzl/plugin/` — language-neutral `host` (loading, dispatch, registration), `registry`, `permissions`, `trust`, `api`; `runtime` (the switch over plugin languages); `lua/` (`host`: prelude and entry points, `sandbox`, `bindings`: the `@lua` functions); `suet/` (Tallow plugins on libtallow-suet: `host`, pure `sandbox` and `codec`, `bindings`: the host functions). A new plugin language is a `runtime` variant plus its own directory (docs/architecture/plugin-host.org)
- `src/szzl/ai/` — local AI music (docs/usage/ai.org): pure `genres` (descriptions and names), `tune` (file names, lyrics, the model's plan), `state` (the flow's state and its step rule), `view` (what the flow looks like: `ai.status`, the flow panel's rows; kept apart from `flow` so the UI does not pull in ai-glib's helper); `flow` (the App's side: `ai.play`, the pump the frame timer calls, compose and render through `src/c/szzl-ai.h` on ai-glib's `AiAcestepClient`, the `deps/ai-glib` submodule)
- `src/szzl/mpd/` — MPD remote control: pure `protocol`, `client` (GIO connection, requests, refresh), `mpd` (the App's side, following MPD on the main screen); the panel is the `mpd` overlay (`C-x M m`, the other `C-x M` keys, docs/usage/mpd.org)
- `src/szzl/ipc/`, `src/szzl/mpris/` — control socket, MPRIS; `src/c/` — the C helpers they use, and `szzl-suet.h` (a Tallow plugin's VM and the host-function trampoline)
- `data/themes/*.yaml`, `data/config.example.yaml`, `data/plugin-api/szzl.tlw` (the module Tallow plugins import), `plugins/examples/*.lua`, `*.tlw`
- `tests/**/*.tlw` (Tallow `test` blocks), `tests/fixtures/`, `tests/live/`, `tests/support/check-docs.sh`, `tests/fuzz/` (tallow fuzz properties, not test suites)
- `config.mk` / `rules.mk` / `Makefile` — build
- `skills/szzl/` — the agent skill for driving and extending szzl

## Rules

- **Pure first.** New functions start `pure` (`pure name :: ...` / `pure fn`); drop it only when tallow reports E0608 and the effect cannot move out. Keep rules (parsing, validation, queue navigation, layout and widgets, key handling, plugin bookkeeping) in pure functions over values and the effects in thin shells around them (docs/architecture/decisions.org, "A functional core, an imperative shell"). State kept in the App threads through pure steps as an owned value: move it out with `replace` and a named placeholder (`US.vacant()`, `Q.nav_vacant()`; `take` only for `?T`, `str`, arrays and maps), step it, store the result (`app.ui = CTL.next_ui(replace(app.ui, US.vacant()), app.reg, key)`, the queue's `Nav`); never copy it to update it. A pure function that changes a borrowed argument in place says so with `@changes(arg)` (`@changes(u)` on the line before `pure set_cursor :: UiState -> ...`, tallow 0.25.1); build strings in a local `Buf`.
- **Contracts.** A pure rule with a real property states it: `requires` for what callers must give, `ensures` for what comes back (a round trip, an invariant, a range, what an operation keeps or changes with `old(e)`, an element-wise property with `forall`/`exists`), never a restatement of the body. They are checked at run time in szzl too, so a clause must hold for every input szzl can meet (no `requires` narrower than what callers pass; fix the code, not the clause) and stay cheap on per-frame paths. `make fuzz` (part of `make tests`) fuzzes every file with a contract; what tallow fuzz cannot generate (a valid queue state, tracks, another module's types, text with szzl's special pieces side by side) gets a property in `tests/fuzz/`; a `requires` never exists only to keep the fuzzer from hanging (since tallow 0.34 it keeps open counts within a million) (docs/development/testing.org, "Contracts and fuzzing").
- **Capabilities.** `src/main.tlw` declares szzl's `uses` set with `sandbox(deferred)`: main parses the command line and reads the config, then applies the sandbox (Landlock, seccomp) or declines it when `sandbox.enabled` is false (`--no-sandbox`), decided by the pure `szzl.core.sandbox.decide`. Nothing untrusted (plugins, sockets, network, playback, subcommands) may run before that decision; tallow requires one on every path through main (E1005). Code that needs more fails to compile (E1002); widen the set only for a real need and record why in docs/development/capabilities.org. `tallow check --caps -I src -I build/release/gen src/main.tlw` shows what each function needs.
- **Everything is a command.** New behaviour is a named command in `core/builtin.tlw` (or a plugin), reachable from keys, the palette, IPC, MPRIS and Lua alike; do not wire a feature to a key directly.
- **Docs move with the code**, in the same commit: a config key changes `src/szzl/config/schema.tlw`, `docs/configuration/reference.org` (a `*** key` heading, which `make tests` checks) and `data/config.example.yaml` (regenerate the defaults part with `szzl config defaults`); a command changes `docs/usage/commands.org`; the IPC schema `docs/ipc/protocol.org`; the plugin API `docs/plugins/api.org` (and `docs/plugins/tallow-api.org` with `data/plugin-api/szzl.tlw` for Tallow plugins); a new `inline c` or `src/c` helper `docs/development/tallow-gaps.org`.
- **Tallow gaps are fixed in tallow** (`../tallow`, its own AGENTS.md and release) when they block real work; the only C workarounds are the ones listed in `docs/development/tallow-gaps.org`, each with its reason.
- Every bug fix comes with a test that fails before it (`tests/**`).
- Plugins never run unapproved: keep `plugins.require_trust` defaulting to true and the sandbox removing what a plugin did not ask for.

## Testing

- `make tests` also runs `tests/support/sandbox-test.sh` (a real daemon with the sandbox on, off in the config and with `--no-sandbox`; skipped without Landlock). It renders each `tests/**/NAME.tlw` with `tallow render --test` and builds it with the program's own flags (so `src/c` helpers and every package are available), runs them with a private `SZZL_CONFIG_DIR`/`SZZL_DATA_DIR`/`SZZL_SOCKET`, then runs `tests/support/check-docs.sh` (every docs directory has `00_index.org` and the org headers, every schema key has a reference heading and appears in `data/config.example.yaml`), ShellCheck and `make fuzz` (`tallow fuzz` on every root with a contract, a fixed seed; each root's report in `build/<type>/fuzz/`).
- Hermetic tests never touch the network or the user's config; network tests go in `tests/live/` (`make test-live`).
- Memory: `make clean DEBUG=1 && make DEBUG=1 ASAN=1 UBSAN=1 tests`.
- The TUI: run `build/release/szzl --sink "fakesink sync=true"` under a pty, or `--daemon` plus `szzl ctl` / `szzl status` for scripted checks. Keep `SZZL_SOCKET` under 108 bytes (a unix socket path limit).
- Pure functions are tested on values: render whole frames with `R.frame(app, inputs)` and drive keys through `CTL.next_ui` / `CTL.action` (tests/ui/).
- Debugging: `make DEBUG=1` renders with `-g`; gdb and `tallow dap` work on .tlw lines (docs/development/debugging.org).

## Workflow

- Work happens in a git worktree under `trees/<name>` on its own branch (`git worktree add trees/<name> -b <branch> master`), never in the main checkout.
- Commits follow Conventional Commits (`feat(radio): ...`, `fix`, `docs`, `test`, `refactor`, `build`, `chore`). Do not push unless asked, except that a version bump is always pushed with its tag (see Versioning).
- Never mutate the host system to get a package: report the Fedora package name instead and add it to `config.mk` (`FEDORA_DEPS_*`) and `docs/getting-started/installing.org`.

## Versioning

The version lives in `config.mk` (`VERSION_MAJOR`, `VERSION_MINOR`, `VERSION_MICRO`) and every release on master carries an annotated tag `v<MAJOR>.<MINOR>.<MICRO>` (e.g. `v0.1.0`) on the commit that sets it. `v0.0.1` is the initial scaffold.

- **Micro** (+1): every change landing on master that changes what is built: bug fixes, patches, small features, options, polish (`fix`, `perf`, small `feat`, `refactor`). Changes that touch only docs, tests or tooling (`docs`, `test`, `ci`, `chore`) do not bump; they ride with the next release.
- **Minor** (+1, micro back to 0): a major feature: a new subsystem, a milestone, or anything that breaks compatibility with earlier versions (config keys, the theme format, CLI flags or output, the IPC protocol, the plugin API, the keymap's command names).
- **Major**: never bumped without asking the user first.
- `PLUGIN_API_VERSION` (config.mk, `szzl.api_version` in Lua, `info.api_version` in Tallow) is separate and not changed by these bumps; it changes only with an incompatible plugin contract.

One bump per landing, the highest kind it contains: an integration that merges several branches bumps once (minor if any is a major feature, else micro).

- **Every landing is released at once.** Each landing on master that changes the build bumps micro (or minor), is tagged and pushed immediately; nothing that changes the build waits on master untagged for a later release.
- **Milestones set the minor.** `docs/roadmap.org` assigns versions to milestones (scaffold = 0.0.1, MVP = 0.1.0, ...). A milestone's completion bumps the minor to the version the roadmap gives it, micro back to 0. Branches merged before the milestone completes are micros of the previous minor. Tag the milestone right after `make clean all` and `make tests` pass with zero warnings; long opt-in suites (`make DEBUG=1 ASAN=1 UBSAN=1 tests`, `make test-live`) run afterwards, and every fix they need lands as its own tagged and pushed micro.
- **Merging a branch** (the usual case): bump in the merge commit itself, so the tag marks the merge and the branch never carries a version:

  ```bash
  git merge --no-ff --no-commit feat/x     # resolve conflicts if any
  $EDITOR config.mk                        # bump VERSION_MINOR or VERSION_MICRO
  make clean all && make tests             # the targets the change needs
  git commit                               # merge message names the new version
  git tag -a v0.2.0 -m 'v0.2.0'
  git push origin master v0.2.0
  ```

  Fast-forward merges have no commit to hold the bump; use `--no-ff`. A merge that lands only docs/tests may fast-forward and is not tagged.
- **Working directly on master**: bump `config.mk` in the change's own commit (or, for a run of commits, in the last one), then tag that commit and push it with the tag.
- Tag only a commit whose `config.mk` matches the tag, after its build and tests pass; never move or delete a pushed tag; a broken release is fixed by the next micro.
