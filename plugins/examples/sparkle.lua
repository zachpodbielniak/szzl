-- SPDX-License-Identifier: AGPL-3.0-or-later
-- sparkle: a visualizer written in Lua. `v` cycles to it after the
-- built-in ones (or `vis.set sparkle`). It gets the width, the height
-- and the spectrum bands (0..1) and returns one string per row.

local chars = { " ", ".", "·", "*", "✦", "✧", "★" }

szzl.visualizer("sparkle", function(w, h, bands)
	local rows = {}
	local n = #bands
	for y = 1, h do
		local line = {}
		for x = 1, w do
			local b = bands[math.floor((x - 1) / w * n * 0.75) + 1] or 0
			local level = b * h
			local k = 1
			if level > h - y + 1 then
				k = math.min(#chars, 2 + math.floor((level - (h - y)) * 2) + ((x * 7 + y * 3) % 2))
			end
			line[x] = chars[k]
		end
		rows[y] = table.concat(line)
	end
	return rows
end)
