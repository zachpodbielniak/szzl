-- a well-behaved test plugin
-- szzl: permissions = net
seen = 0
szzl.on("track.change", function(e) seen = seen + 1 end)
szzl.command("test.echo", function(args) return "echo:" .. table.concat(args, ",") end, "echo the arguments")
szzl.source("testsrc", function(q) return { { uri = "http://x.example/" .. q, title = "T " .. q, artist = "A" } } end)
