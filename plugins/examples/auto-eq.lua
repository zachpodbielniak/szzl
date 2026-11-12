-- SPDX-License-Identifier: AGPL-3.0-or-later
-- auto-eq: pick an equalizer preset from the genre tag (or a radio
-- station's tags) whenever the track changes. No permissions needed.
--
-- settings: plugins.settings.auto-eq.default: flat

local rules = {
	{ "rock", "rock" }, { "metal", "rock" }, { "punk", "rock" },
	{ "pop", "pop" }, { "jazz", "jazz" }, { "blues", "jazz" },
	{ "classical", "classical" }, { "orchestra", "classical" },
	{ "electronic", "electronic" }, { "techno", "electronic" }, { "house", "electronic" },
	{ "trance", "electronic" }, { "dnb", "bass" }, { "hip", "bass" }, { "rap", "bass" },
	{ "podcast", "podcast" }, { "talk", "podcast" }, { "news", "podcast" },
}

local function preset_for(text)
	text = (text or ""):lower()
	for _, r in ipairs(rules) do
		if text:find(r[1], 1, true) then return r[2] end
	end
	return szzl.settings.default or "flat"
end

local current
local function apply(e)
	local p = preset_for((e["track.extra.genre"] or "") .. " " .. (e["track.extra.tags"] or ""))
	if p ~= current then
		current = p
		szzl.run("eq.set " .. p)
	end
end

szzl.on("track.change", apply)
szzl.command("auto-eq.show", function() return "auto-eq: " .. (current or "none") end, "the preset auto-eq chose")
