const http = require('node:http'),
	{McpServer, createMcpHandler, validateHostHeader} = require('@modelcontextprotocol/server'),
	{toNodeHandler} = require('@modelcontextprotocol/node'),
	{text} = require('./text.cjs');

function createServer(runtime) {
	let server = new McpServer({name: 'dots-cloud', version: runtime.version});

	server.registerTool('get_status', {
		description: text('status_description'),
		annotations: {readOnlyHint: true, openWorldHint: false}
	}, async () => {
		let status = {version: runtime.version, started_at: runtime.startedAt};

		runtime.report('info', 'mcp', 'get_status');
		return {
			content: [{type: 'text', text: JSON.stringify(status)}],
			structuredContent: status
		};
	});
	return server;
}

exports.create = runtime => {
	let endpoint = new URL('http://127.0.0.1/mcp'),
		onerror = error => runtime.report('error', 'mcp', 'transport', {error}),
		handler = createMcpHandler(() => createServer(runtime), {onerror}),
		forward = toNodeHandler(handler, {onerror});

	/**
	 * @param {http.IncomingMessage} request
	 * @param {http.ServerResponse} response
	 */
	function handleRequest(request, response) {
		if (request.url !== endpoint.pathname) {
			response.writeHead(404).end();
			return;
		}
		let {host, origin} = request.headers;

		if (!validateHostHeader(host, [endpoint.hostname, 'localhost']).ok || (origin !== undefined && origin !== endpoint.origin)) {
			response.writeHead(403).end();
			return;
		}
		if (request.method === 'HEAD') {
			response.writeHead(204, {'Cache-Control': 'no-store', 'X-Dots-Cloud-Pid': String(process.pid)}).end();
			return;
		}
		forward(request, response).catch(error => {
			onerror(error);
			response.destroy();
		});
	}

	let server = http.createServer(handleRequest);

	return {
		server,
		endpoint,
		async close() {
			if (!server.listening) {
				await handler.close();
				return;
			}
			let closed = new Promise((resolve, reject) => {
					server.close(error => error ? reject(error) : resolve());
				}),
				deadline = setTimeout(() => server.closeAllConnections(), 3000);

			try {
				await Promise.all([closed, handler.close()]);
			} finally {
				clearTimeout(deadline);
				server.closeAllConnections();
			}
		}
	};
};
