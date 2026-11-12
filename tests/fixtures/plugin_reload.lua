-- a test plugin that reloads every plugin (itself included) from inside its own calls
szzl.command("test.reload", function(args) return "reloaded " .. szzl.run("plugins.reload") end, "reload all plugins from a plugin")
szzl.on("plugin.reload-me", function(e) szzl.run("plugins.reload") end)
