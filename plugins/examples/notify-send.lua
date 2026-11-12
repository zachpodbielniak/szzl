-- SPDX-License-Identifier: AGPL-3.0-or-later
-- notify-send: a desktop notification for every new track or stream title.
-- szzl: permissions = exec

local function shell_quote(s)
	return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function notify(summary, body)
	os.execute("notify-send -a szzl -i audio-x-generic " .. shell_quote(summary) .. " " .. shell_quote(body) .. " >/dev/null 2>&1 &")
end

szzl.on("track.change", function(e)
	if e["track.kind"] == "radio" then
		notify(e["track.station"], "")
	else
		notify(e["track.title"], e["track.artist"] or "")
	end
end)

szzl.on("track.title", function(e)
	notify(e.title, e["track.station"] or "")
end)
