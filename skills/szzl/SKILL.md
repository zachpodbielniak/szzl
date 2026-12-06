---
name: szzl
description: >
  Drive, configure and extend szzl (Sound-Zone Zen Loader), the terminal music and internet radio
  player: control a running szzl (szzl ctl/status/subscribe, the JSON socket, MPRIS), edit
  ~/.config/szzl/config.yaml, write themes and Lua or Tallow plugins, build and test the source tree.
  Use for "szzl", "play music", "internet radio", "szzl plugin", "szzl theme".
---

# Skill: szzl

szzl is a terminal music player written in Tallow: local files, playlists, internet radio (Radio Browser, ICY titles), a visualizer, an equalizer, YAML themes, Lua and Tallow plugins, a control socket and MPRIS. Every action is a named command; keys, `szzl ctl`, MPRIS and plugins all run the same commands.

## When to Use

- The user wants music or radio played, skipped, searched, queued or saved, from a script or from this session.
- Writing or fixing `~/.config/szzl/config.yaml`, a theme (`~/.config/szzl/themes/NAME.yaml`) or a plugin (`~/.config/szzl/plugins/NAME.lua` or `NAME.tlw`).
- Working on the szzl source tree (read its `AGENTS.md` first).

## Instructions

### 1. Is szzl running?

```bash
szzl status                 # one JSON line: state, volume, track.* fields; error when not running
szzl --version
```
Not running: start it in a terminal (`szzl ~/Music`) or headless (`szzl --daemon ~/Music &`). Never start the TUI from a non-interactive shell; use `--daemon`.

### 2. Control it

```bash
szzl ctl player.toggle | player.next | player.prev | player.stop
szzl ctl player.seek -10            # seconds (2.5 too); player.seek_to 50%
szzl ctl volume.set 40              # volume.up / volume.down / volume.mute
szzl ctl queue.add ~/Music/Album    # files, dirs, playlists, URLs; queue.play_uri URL plays now
szzl ctl radio.search "groove salad"   # also radio.tag jazz, radio.country DE, radio.top
szzl ctl view.radio && szzl ctl cursor.select   # play the first result
szzl ctl radio.favorite             # star the playing station
szzl ctl theme.set nord             # eq.set rock, vis.set pop, playback.shuffle on, playback.repeat all
szzl ctl queue.save night.m3u
szzl commands                       # every built-in command with arguments and help
szzl subscribe track.change track.title   # JSON event lines until the player exits
szzl ctl mpd.toggle                 # MPD remote control: mpd.next/prev/stop/volume +5/seek +10/random/add URI
szzl ctl mpd.status                 # MPD's status and song as JSON (mpd.host/port or $MPD_HOST)
szzl ctl ai.play lofi               # endless AI music made by a local ace-server (ai.url); ai.lyrics on, ai.status, ai.stop, ai.genres
```
Replies are `{"ok": true, "result": "..."}` or `{"ok": false, "error": "..."}`. Raw protocol: one JSON object per line on `$XDG_RUNTIME_DIR/szzl.sock` (`{"cmd": NAME, "args": [...]}`, `{"status": true}`, `{"commands": true}`, `{"subscribe": [...]}`). Media keys and `playerctl` work through MPRIS (`org.mpris.MediaPlayer2.szzl`).

### 3. Configure it

- `szzl config defaults` prints every key with its default; `szzl config keys` lists them; `szzl config check` validates the file.
- Sections: `audio`, `playback`, `ui`, `library`, `radio`, `mpd`, `plugins`, `ipc`, `mpris`, `sandbox`, `log`, plus `keys:` (key -> command line, `none` unbinds) and `plugins.settings.<plugin>.<name>`.
- One run only: `szzl --set ui.fps=60 -t gruvbox-dark --volume 30 ...`. Live: `szzl ctl config.set ui.theme nord`, `szzl ctl config.reload`.
- Reference: `docs/configuration/reference.org` in the source tree.

### 4. Themes

A YAML file with `name`, `variant`, `colors` (base mantle crust surface0-2 overlay0-2 text subtext0-1 accent accent2 success warning error, `#rrggbb`), `spectrum` (three colours, low to high) and `transparent`. Missing colours fall back to Catppuccin Mocha. Put it in `~/.config/szzl/themes/` and `szzl ctl theme.set NAME`; `szzl themes` lists what szzl finds.

### 5. Plugins

```lua
-- ~/.config/szzl/plugins/hello.lua
-- szzl: permissions = net        (optional: io, exec, net)
szzl.on("track.change", function(e) szzl.notify("now: " .. e["track.display"]) end)
szzl.command("hello.say", function(args) return "hi " .. table.concat(args, " ") end, "say hi")
szzl.bind("H", "hello.say there")
```
API: `szzl.on/command/bind/run/notify/log/track/status/config/enqueue/emit/visualizer/source/http_get`, `szzl.settings`, `szzl.name`, `szzl.api_version` (1). A plugin loads only after `szzl plugins trust NAME` (SHA-256 of the exact file); `szzl plugins list` shows status and permissions; `szzl ctl plugins.reload` reloads (also safe from inside a plugin: it runs once the plugin's call returns). szzl itself runs sandboxed (Landlock): even a plugin with `io` can write only under the home directory, `/tmp`, `/run/user`, `/run/media`, `/media`, `/mnt` and `/dev` (unless the user set `sandbox.enabled: false` or ran `--no-sandbox`; `szzl status` shows `"sandbox": "active"` or `"declined"`). Full API: `docs/plugins/api.org`.

A plugin may also be Tallow (`NAME.tlw`, szzl >= 0.2.0), run on a sandboxed suet VM per plugin. It is functions szzl calls, not callbacks: a pure `manifest` registers, `init` makes the state, `on_event` is a reducer, commands return `(State, str)`:
```tallow
/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* szzl: permissions = net        (optional: io, exec, net; io also takes `szzl: paths = ~/x`) */
import szzl;

struct State { seen: i64 }

pure fn manifest(info: szzl.Info) -> own szzl.Manifest {
	return szzl.key(szzl.command(szzl.on(szzl.manifest(), "track.change"), "hello.say", "say hi", "WHO"), "H", "hello.say there");
}
pure fn init(info: szzl.Info) -> own State { return State { seen = 0 }; }
fn on_event(s: own State, ev: szzl.Event) -> own State {
	var st = s;
	st.seen += 1;
	szzl.notify("now: ${szzl.field(ev, "track.display")}");
	return st;
}
pure fn on_command(s: own State, name: str, args: [str]) -> own (State, str) {
	let text = "hi ${args.join(" ")} (${s.seen} tracks)";
	return (s, text);
}
```
Stateless plugins drop `init` and the `s` parameter; `visualize(name, w, h, bands) -> own [str]` and `search(source, query) -> own [szzl.Item]` draw and search. Effects are the module's host functions (`szzl.run/notify/log/bind/track/status/config/enqueue/emit/http_get/now/date`; an HTTP reply is an `HttpReply` event). Check with `tallow check -I <szzl>/data/plugin-api NAME.tlw` (installed: `$PREFIX/share/szzl/plugin-api`). Same trust, `plugins.disabled`, reload. Each call is limited (`plugins.tallow.max_steps`, `max_memory`); a panic, limit or denial fails only that call, and `plugins.max_failures` (5) failures in a row unload the plugin. No GIR unless `plugins.tallow.gir` lists it. Entry points are checked at load: a wrong signature (say `on_event(s: own State, ev: str)`) keeps the plugin out with a log line naming the one expected. A command's `State` never leaves the VM, so it may hold any Tallow value. Guide: `docs/plugins/tallow.org`; module reference: `docs/plugins/tallow-api.org`; examples `plugins/examples/*-tlw.tlw`.

### 6. The source tree

```bash
make check-deps && make && make tests      # zero warnings, all tests and make fuzz (tallow >= 0.36.0 with libtallow-suet)
make fuzz FUZZ_RUNS=2000                   # tallow fuzz over every contract, longer
make verify                                # tallow verify on the integer contracts (needs z3 or cvc5)
make clean DEBUG=1 && make DEBUG=1 ASAN=1 UBSAN=1 tests   # memory and UB checks
make DEBUG=1 && gdb --args build/debug/szzl --daemon --sink "fakesink sync=true" DIR   # .tlw lines
tallow check --caps -I src -I build/release/gen src/main.tlw   # what each function needs
```
- Pure first: new functions are `pure`; rules (parsing, queue navigation, layout and widgets, keys, plugin bookkeeping) stay pure over values, effects go in thin shells. Rendering is `R.frame(app, inputs) -> Frame` (pure) inside `R.draw`; keys are `CTL.next_ui` (an owned `UiState` in, the next out) + `CTL.action` (pure) inside `CTL.key`; the queue's rules are pure on an owned `Nav`. State in the App threads through pure steps with `replace(app.ui, US.vacant())` (tallow 0.25), never a copy; in-place helpers on a borrowed value are `@changes(u)` before a `pure name :: ...` signature (tallow 0.25.1); strings are built in a local `Buf`.
- Units of measure (`szzl.core.units`, tallow 0.30): positions and durations are `i64<ms>`, the monotonic clock and deadlines `i64<us>`, GStreamer's clock `i64<ns>`, seek steps and timeouts `i64<s>`, EQ gains `f64<dB>`; `ms`/`us`/`ns` are scaled units of `s`: convert with `x.to<U>()` where exact (`5<s>.to<ms>()`) and the truncating `s_of_ms`, `ms_of_us`, `s_of_us`, `ms_of_ns` (or rounding `ms_of_fs`) going down on integers; write helpers over any unit as `fn f<unit u>(x: f64<u>)`; strip with `as i64` only at C/GIR, strings and maps. Plugins and IPC see plain numbers.
- Contracts: pure rules state real properties as `requires`/`ensures` (round trips, the queue's `nav_ok` invariant, ranges); `old(e)` relates a result to its input (`q.tracks.len() == old(q.tracks.len()) + 1`) and `forall`/`exists` state element-wise properties, inside clauses only; they are checked at run time, so a clause must hold for every input szzl meets and stay cheap on per-frame paths. `make fuzz` (in `make tests`) runs `tallow fuzz` on every file with one and on the properties in `tests/fuzz/` (`docs/development/testing.org`).
- `src/main.tlw` declares the capabilities (`uses ..., sandbox(deferred)`): main reads the command line and config, then `SB.decide(cfg, o.sets)` (pure) picks `sandbox_apply()` or `sandbox_decline(reason)` (`sandbox.enabled`, `--no-sandbox`) before anything untrusted runs; every path through main must decide (E1005). Needing more is a compile error (E1002) — widen only with a reason in `docs/development/capabilities.org`. `tests/support/sandbox-test.sh` checks both modes on a real daemon.
- Plugins: the host is language-neutral (`plugin/host`, `registry`, `permissions`, `trust`, `api`); `plugin/runtime.tlw` switches over languages; Lua lives in `plugin/lua/`, Tallow-on-suet in `plugin/suet/` (`host`, pure `sandbox` and `codec`, `bindings`; the C glue `src/c/szzl-suet.h`; the module plugins import `data/plugin-api/szzl.tlw`). A new plugin language is a `Runtime` variant plus its own directory (`docs/architecture/plugin-host.org`).
- Debugging with gdb or `tallow dap` (Emacs dape): `docs/development/debugging.org`.
Follow `AGENTS.md`: worktrees in `trees/`, Conventional Commits, docs in the same commit (a config key needs its `*** key` heading in `docs/configuration/reference.org` — `make tests` checks), versioning by annotated tags with the bump in the `--no-ff` merge commit. Never install host packages; report Fedora package names (`make print-deps`).

## Output Format

- Commands run and their JSON replies, summarised (what plays now, what changed).
- For config, themes and plugins: the YAML, Lua or Tallow written, where it went, and the command that applies it.

## Constraints

- Do not trust a plugin on the user's behalf without showing them what it does and which permissions it asks for.
- Do not start the TUI from a non-interactive context; use `--daemon` and `szzl ctl`.
- Do not edit `~/.config/szzl/config.yaml` without saying which keys change.
