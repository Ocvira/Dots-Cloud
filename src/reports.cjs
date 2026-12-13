const fs = require('node:fs'),
	path = require('node:path'),
	{text} = require('./text.cjs');

function serialize(key, value) {
	if (value instanceof Error) {
		return {
			name: value.name,
			message: value.message,
			stack: value.stack,
			code: value.code,
			cause: value.cause,
			errors: value.errors
		};
	}
	return value;
}

exports.write = (directory, level, source, operation, details = {}) => {
	let at = new Date().toISOString(),
		entry = {at, level, source, operation, ...details};

	try {
		let line = JSON.stringify(entry, serialize),
			file = path.join(directory, at.slice(0, 10) + '.jsonl');

		if (level === 'error') {
			console.error(entry.message ?? entry.error?.message ?? line);
		} else {
			console.log(line);
		}
		fs.appendFileSync(file, line + '\n', {mode: 0o600});
	} catch (error) {
		console.error(text('reports_failure'), error, entry);
	}
};
