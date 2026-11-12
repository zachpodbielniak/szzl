-- SPDX-License-Identifier: AGPL-3.0-or-later
-- somafm: a source plugin. `:source.search somafm drone` lists SomaFM
-- channels matching the words; enter plays one. Sources are how
-- services szzl does not know reach the queue.

local channels = {
	{ "groovesalad", "Groove Salad", "ambient downtempo chill" },
	{ "dronezone", "Drone Zone", "ambient drone space" },
	{ "deepspaceone", "Deep Space One", "ambient space electronic" },
	{ "secretagent", "Secret Agent", "lounge spy jazz" },
	{ "lush", "Lush", "vocal chill electronic" },
	{ "defcon", "DEF CON Radio", "electronic hacker" },
	{ "beatblender", "Beat Blender", "house downtempo" },
	{ "bootliquor", "Boot Liquor", "americana country" },
	{ "indiepop", "Indie Pop Rocks", "indie pop rock" },
	{ "sonicuniverse", "Sonic Universe", "jazz nu-jazz" },
	{ "thetrip", "The Trip", "progressive house trance" },
	{ "vaporwaves", "Vaporwaves", "vaporwave electronic" },
}

szzl.source("somafm", function(query)
	local out = {}
	query = (query or ""):lower()
	for _, c in ipairs(channels) do
		local hay = (c[2] .. " " .. c[3]):lower()
		local ok = true
		for word in query:gmatch("%S+") do
			if not hay:find(word, 1, true) then ok = false end
		end
		if ok then
			table.insert(out, { uri = "https://ice6.somafm.com/" .. c[1] .. "-128-mp3", title = c[2], artist = "SomaFM" })
		end
	end
	return out
end)
