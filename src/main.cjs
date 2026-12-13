const {once} = require('node:events'),
	{version} = require('../package.json'),
	store = require('./store.cjs'),
	reports = require('./reports.cjs'),
	{failure, text} = require('./text.cjs');

async function start(runtime) {
	process.chdir(store.paths.application);
	let port = store.readPort(),
		mcp = require('./mcp.cjs').create(runtime),
		stopping = false;

	async function stop() {
		if (stopping) {
			return;
		}
		stopping = true;
		let running = mcp.server.listening;

		try {
			await mcp.close();
			if (running) {
				runtime.report('info', 'cloud', 'stop');
			}
		} catch (error) {
			runtime.report('error', 'cloud', 'stop', {error});
			process.exitCode = 1;
		}
	}

	function listenFailed(error) {
		let message = error.code === 'EADDRINUSE' ? text('port_busy', {port}) : error.message;

		runtime.report('error', 'mcp', 'listen', {message, error});
		process.exitCode = 1;
		return stop();
	}

	mcp.endpoint.port = String(port);
	try {
		mcp.server.listen({host: mcp.endpoint.hostname, port});
		await once(mcp.server, 'listening');
	} catch (error) {
		return listenFailed(error);
	}
	mcp.server.on('error', listenFailed);
	process.on('SIGINT', stop);
	process.on('SIGTERM', stop);
	runtime.report('info', 'cloud', 'start', {version, pid: process.pid, mcp: mcp.endpoint.href});
}

async function main(runtime) {
	let [command, port, extra] = process.argv.slice(2),
		valid = command === 'start' ? port === undefined : ['init', 'set-port'].includes(command) && port !== undefined;

	if (!valid || extra !== undefined) {
		throw failure('usage');
	}
	store.prepareLogs(command === 'init');
	runtime.report = (level, source, operation, details) => reports.write(store.paths.logs, level, source, operation, details);

	if (command !== 'start') {
		store.savePort(Number(port), command === 'init');
		console.log(text('config_saved', {path: store.paths.config}));
		return;
	}
	await start(runtime);
}

let runtime = {version, startedAt: new Date().toISOString(), openDatabase: store.openDatabase};

main(runtime).catch(error => {
	if (runtime.report) {
		runtime.report('error', 'cloud', process.argv[2], {error});
	} else {
		console.error(error.message);
	}
	process.exitCode = 1;
});
