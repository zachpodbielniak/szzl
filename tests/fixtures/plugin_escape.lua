-- tries to reach outside the sandbox; every probe must be nil
probes = {
	io = io ~= nil,
	execute = os.execute ~= nil,
	dofile = dofile ~= nil,
	require = require ~= nil,
	debug = debug ~= nil,
	http = szzl.http_get ~= nil,
}
