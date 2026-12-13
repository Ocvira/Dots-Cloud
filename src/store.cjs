const fs = require('node:fs'),
	path = require('node:path'),
	{randomUUID} = require('node:crypto'),
	{failure} = require('./text.cjs');

const application = fs.realpathSync(path.resolve(__dirname, '..')),
	directory = path.basename(application) === 'app' ? path.dirname(application) : application,
	data = path.join(directory, 'data'),
	config = path.join(data, 'config.json'),
	database = path.join(data, 'cloud.sqlite'),
	logs = path.join(data, 'logs');

exports.paths = {application, data, config, database, logs};

function privateDirectory(directory, create) {
	let entry = fs.lstatSync(directory, {throwIfNoEntry: false});

	if (!entry && create) {
		fs.mkdirSync(directory, {mode: 0o700});
		return;
	}
	if (!entry) {
		throw failure('config_missing', {path: config});
	}
	if (!entry.isDirectory() || (process.platform !== 'win32' && (entry.uid !== process.getuid() || (entry.mode & 0o077) !== 0))) {
		throw failure('private_directory', {path: directory});
	}
}

function validatePort(port) {
	if (!Number.isInteger(port) || port < 1024 || port > 65535) {
		throw failure('port_invalid', {path: config});
	}
}

exports.prepareLogs = initialize => {
	privateDirectory(data, initialize);
	privateDirectory(logs, true);
};

function readConfig() {
	let entry = fs.lstatSync(config, {throwIfNoEntry: false});

	if (!entry) {
		throw failure('config_missing', {path: config});
	}
	if (!entry.isFile()) {
		throw failure('config_invalid', {path: config});
	}
	let contents = fs.readFileSync(config, 'utf8'),
		settings;

	try {
		settings = JSON.parse(contents);
	} catch (error) {
		throw Object.assign(failure('config_invalid', {path: config}), {cause: error});
	}
	validatePort(settings?.port);
	return settings;
}

exports.readPort = () => readConfig().port;

exports.savePort = (port, initialize) => {
	validatePort(port);
	if (initialize && fs.lstatSync(config, {throwIfNoEntry: false})) {
		throw failure('config_exists', {path: config});
	}

	let settings = initialize ? {} : readConfig(),
		temporary = path.join(data, '.config-' + randomUUID()),
		file = fs.openSync(temporary, 'wx', 0o600);

	try {
		settings.port = port;
		fs.writeFileSync(file, JSON.stringify(settings) + '\n');
		if (initialize) {
			fs.linkSync(temporary, config);
		} else {
			fs.renameSync(temporary, config);
		}
	} finally {
		fs.closeSync(file);
		fs.rmSync(temporary, {force: true});
	}
};

exports.openDatabase = () => {
	let entry = fs.lstatSync(database, {throwIfNoEntry: false});

	if (!entry) {
		fs.closeSync(fs.openSync(database, 'wx', 0o600));
	} else if (!entry.isFile()) {
		throw failure('database_invalid_file', {path: database});
	}

	let {DatabaseSync} = require('node:sqlite');

	return new DatabaseSync(database);
};
