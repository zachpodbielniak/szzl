-- SPDX-License-Identifier: AGPL-3.0-or-later
-- scrobble-log: append every track that played for at least half its
-- length (or 4 minutes, or any stream title) to a CSV listening log.
-- szzl: permissions = io
--
--   2026-11-12T09:41:07,Miles Davis,So What,Kind of Blue,local

local home = os.getenv("HOME") or "/tmp"
local file = (szzl.settings.file or "~/.local/share/szzl/listened.csv"):gsub("^~", home)
local started, pending = 0, nil

local function csv(s)
	s = tostring(s or "")
	if s:find('[,"\n]') then s = '"' .. s:gsub('"', '""') .. '"' end
	return s
end

local function log(t)
	local f = io.open(file, "a")
	if not f then return end
	f:write(table.concat({ os.date("%Y-%m-%dT%H:%M:%S"), csv(t.artist), csv(t.title), csv(t.album), csv(t.kind) }, ","), "\n")
	f:close()
end

local function flush()
	if not pending then return end
	local played = os.time() - started
	local need = math.min(240, math.max(30, (tonumber(pending.duration_ms) or 0) / 2000))
	if played >= need then log(pending) end
	pending = nil
end

szzl.on("track.change", function(e)
	flush()
	started = os.time()
	pending = { artist = e["track.artist"], title = e["track.title"], album = e["track.album"],
		kind = e["track.kind"], duration_ms = e["track.duration_ms"] }
end)
szzl.on("track.title", function(e)
	log({ artist = e["track.station"], title = e.title, album = "", kind = "radio" })
end)
szzl.on("app.quit", flush)
