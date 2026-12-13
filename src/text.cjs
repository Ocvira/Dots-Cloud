const messages = require('../en.json');

exports.text = (key, values = {}) => messages[key].replace(/\{(\w+)}/g, (match, name) => values[name] ?? match);

exports.failure = (key, values) => new Error(exports.text(key, values));
