-- SPDX-License-Identifier: AGPL-3.0-or-later
-- now-playing: keep ~/.cache/szzl/now-playing.txt holding what plays,
-- for status bars (gowlbar, waybar, tmux) that read a file.
-- szzl: permissions = io
--
-- settings (config.yaml):
--   plugins:
--     settings:
--       now-playing:
--         file: ~/.cache/szzl/now-playing.txt
--         format: "{artist} - {title}"

local home = os.getenv("HOME") or "/tmp"
local file = (szzl.settings.file or "~/.cache/szzl/now-playing.txt"):gsub("^~", home)
local format = szzl.settings.format or "{display}"

local function render(fields)
	return (format:gsub("{([%w_.]+)}", function(key)
		return fields["track." .. key] or fields[key] or ""
	end))
end

local function write(text)
	local f = io.open(file, "w")
	if f then
		f:write(text, "\n")
		f:close()
	end
end

szzl.on("track.change", function(e) write(render(e)) end)
szzl.on("track.title", function(e) write(render(e)) end)
szzl.on("playback.state", function(e)
	if e.state == "stopped" then write("") end
end)
szzl.on("app.quit", function() write("") end)
