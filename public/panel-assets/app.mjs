import * as UI from './ui.mjs';
import * as Settings from './settings.mjs';
import * as Stream from './stream.mjs';

const PAGE_SIZE = 50,
	VIEW_LABELS = {
		home: 'panel_home',
		twitch: 'service_twitch',
		telegram: 'service_telegram',
		mcp: 'panel_mcp',
		console: 'panel_console',
		settings: 'panel_settings'
	},
	STATUS_VIEWS = ['twitch', 'telegram', 'mcp', 'settings'];

let offset = 0,
	total = 0,
	statusRequest,
	el_menu = document.querySelector('#panel-menu'),
	el_refresh = document.querySelector('#refresh'),
	el_statuses = new Map(Array.from(document.querySelectorAll('[data-status]'), el_slot => [el_slot.dataset.status, el_slot]));

for (let el_node of document.querySelectorAll('[data-key]')) {
	el_node.textContent = UI.text(el_node.dataset.key);
}
for (let el_node of document.querySelectorAll('[data-label]')) {
	el_node.setAttribute('aria-label', UI.text(el_node.dataset.label));
	el_node.title = UI.text(el_node.dataset.label);
}

function statusCard(name, value, detail = []) {
	let el_card = UI.element('details', undefined, 'card status-card ' + value.state),
		el_summary = UI.element('summary'),
		el_value = UI.element('span', undefined, 'status-value'),
		el_info = UI.element('div', undefined, 'status-info');

	el_value.append(UI.element('span', undefined, 'dot'), UI.element('span', UI.text('status_' + value.state)));
	el_summary.append(UI.element('span', UI.text('service_' + name), 'status-name'), el_value);
	if (value.account) {
		el_info.append(UI.element('p', value.account));
	}
	if (value.checked_at) {
		el_info.append(UI.element('p', UI.text('panel_checked') + ': ' + UI.time(value.checked_at)));
	}
	if (value.error) {
		el_info.append(UI.element('p', value.error, 'error-text'));
	}
	for (let line of detail) {
		el_info.append(UI.element('p', line));
	}
	el_card.append(el_summary, el_info);
	return el_card;
}

function replaceStatus(name, value, detail) {
	let el_slot = el_statuses.get(name),
		el_card = statusCard(name, value, detail);

	el_card.open = el_slot.querySelector('details')?.open ?? false;
	el_slot.replaceChildren(el_card);
}

async function refreshStatus(check = false) {
	if (statusRequest) {
		if (!check) {
			return;
		}
		await statusRequest;
	}
	if (check) {
		for (let name of el_statuses.keys()) {
			replaceStatus(name, {state: 'checking'});
		}
	}

	statusRequest = UI.request('/api/status' + (check ? '?check=true' : ''));
	try {
		let status = await statusRequest,
			listener = status.listener,
			telegram = status.services.telegram,
			phase = !telegram.configured ? 'not_configured' : !listener.running ? 'stopped' : listener.error ? 'error' : listener.phase || 'unknown';

		if (listener.running && (phase === 'polling' || phase === 'processing') && Date.now() - Date.parse(listener.at) > (phase === 'polling' ? 45000 : 120000)) {
			phase = 'unknown';
		}
		replaceStatus('tunnel', {
			state: status.tunnel.ready ? 'tunnel_ready' : status.tunnel.running ? 'unavailable' : 'stopped',
			error: status.tunnel.error
		}, status.tunnel.http_status ? ['HTTP ' + status.tunnel.http_status] : []);
		replaceStatus('telegram', {
			...telegram,
			state: phase,
			error: listener.error || telegram.error
		}, [UI.text('panel_access') + ': ' + UI.text('status_' + telegram.state)]);
		for (let name of ['slack', 'ydisk', 'twitch', 'files']) {
			replaceStatus(name, status.services[name]);
		}
		try {
			Stream.render(status.stream);
		} catch (error) {
			UI.notice(error.message, true);
			console.error(error);
		}
	} catch (error) {
		for (let name of el_statuses.keys()) {
			replaceStatus(name, {state: 'unknown', error: error.message});
		}
		throw error;
	} finally {
		statusRequest = undefined;
	}
}

function reportDetail(entry) {
	let el_dialog = document.querySelector('#report-detail'),
		el_content = document.querySelector('#report-content');

	document.querySelector('#report-title').textContent = entry.source + ' / ' + entry.operation;
	el_content.replaceChildren(UI.element('p', UI.time(entry.at), 'muted'));
	for (let [key, value] of Object.entries(entry)) {
		if (!['at', 'source', 'operation'].includes(key)) {
			let labels = {
				level: 'report_level',
				params: 'report_params',
				result: 'report_result',
				error: 'report_error',
				duration_ms: 'report_duration_ms',
				message: 'report_message'
			};

			el_content.append(UI.element('h3', labels[key] ? UI.text(labels[key]) : key), UI.element('pre', typeof value === 'string' ? value : JSON.stringify(value, null, 2)));
		}
	}
	let el_raw = UI.element('details', undefined, 'parameters');

	el_raw.append(UI.element('summary', UI.text('panel_raw')), UI.element('pre', JSON.stringify(entry, null, 2)));
	el_content.append(el_raw);
	el_dialog.showModal();
}

async function refreshReports() {
	let values = new URLSearchParams(new FormData(document.querySelector('#log-filter')));

	values.set('offset', String(offset));
	values.set('limit', String(PAGE_SIZE));
	let result = await UI.request('/api/reports?' + values),
		el_reports = document.querySelector('#reports');

	total = result.total;
	el_reports.replaceChildren();
	for (let entry of result.entries) {
		let el_row = document.createElement('tr'),
			el_operation = document.createElement('td'),
			el_button = UI.button('panel_details', () => reportDetail(entry)),
			el_result = document.createElement('td');

		el_button.textContent = entry.operation;
		el_button.title = entry.error?.message || UI.text('panel_details');
		el_operation.append(el_button);
		let resultLabel = entry.level === 'error' ? 'error' : entry.level === 'warning' ? 'panel_warning' : entry.source === 'settings' ? 'panel_saved' : entry.duration_ms !== undefined ? 'panel_success' : 'panel_event';

		el_result.append(UI.element('span', UI.text(resultLabel), 'badge ' + entry.level));
		el_row.append(UI.element('td', new Date(entry.at).toLocaleTimeString('en-GB')), UI.element('td', entry.source), el_operation, el_result,
			UI.element('td', entry.duration_ms === undefined ? '—' : entry.duration_ms + ' ms'));
		el_reports.append(el_row);
	}
	if (!result.entries.length) {
		let el_empty = UI.element('td', UI.text('log_empty'), 'empty'),
			el_row = document.createElement('tr');

		el_empty.colSpan = 5;
		el_row.append(el_empty);
		el_reports.append(el_row);
	}
	document.querySelector('#log-count').textContent = UI.text('panel_log_range', {
		from: total ? offset + 1 : 0,
		to: offset + result.entries.length,
		total
	});
	document.querySelector('#newer').disabled = offset === 0;
	document.querySelector('#older').disabled = offset + PAGE_SIZE >= total;
	document.querySelector('#download-log').href = '/api/reports/download?' + new URLSearchParams({day: result.day});
}

async function refreshTools() {
	let tools = await UI.request('/api/tools'),
		el_list = document.querySelector('#tool-list');

	el_list.replaceChildren();
	for (let tool of tools) {
		let el_tool = UI.element('details', undefined, 'card tool'),
			el_summary = UI.element('summary'),
			el_description = UI.element('div', undefined, 'tool-description'),
			el_label = UI.element('label', undefined, 'check'),
			el_enabled = document.createElement('input'),
			el_form = document.createElement('form'),
			el_args = document.createElement('textarea'),
			el_button = UI.element('button', UI.text('panel_execute'), 'primary'),
			el_result = document.createElement('div'),
			el_schema = UI.element('details', undefined, 'parameters');

		el_enabled.type = 'checkbox';
		el_enabled.setAttribute('role', 'switch');
		el_enabled.checked = tool.enabled;
		el_label.append(el_enabled, UI.text('panel_enabled'));
		el_label.addEventListener('click', event => event.stopPropagation());
		el_enabled.addEventListener('change', () => UI.run(async () => {
			try {
				await UI.request('/api/tools/' + tool.name, {enabled: el_enabled.checked}, 'PUT');
			} catch (error) {
				el_enabled.checked = !el_enabled.checked;
				throw error;
			}
		}, el_enabled));
		el_args.value = '{}';
		el_args.setAttribute('aria-label', UI.text('panel_arguments'));
		el_description.append(UI.element('code', tool.name), UI.element('p', tool.description));
		el_summary.append(el_description, el_label);
		el_schema.append(UI.element('summary', UI.text('panel_schema')), UI.element('pre', JSON.stringify(tool.inputSchema, null, 2)));
		el_form.append(el_args, el_button);
		el_form.addEventListener('submit', async event => {
			event.preventDefault();
			await UI.run(async () => {
				let result = await UI.request('/api/tools/' + tool.name, JSON.parse(el_args.value));

				el_result.replaceChildren();
				for (let item of result.content || []) {
					if (item.type === 'image') {
						let el_image = document.createElement('img');

						el_image.src = 'data:' + item.mimeType + ';base64,' + item.data;
						el_image.alt = tool.name;
						el_result.append(el_image);
					} else if (item.type === 'text') {
						el_result.append(UI.element('pre', item.text));
					}
				}
			}, el_button);
		});
		el_tool.append(el_summary, el_schema, el_form, el_result);
		el_list.append(el_tool);
	}
}

function currentView() {
	let view = location.hash.slice(1);

	if (view === 'tools') {
		return 'mcp';
	}
	return Object.hasOwn(VIEW_LABELS, view) ? view : 'home';
}

async function showView() {
	let view = currentView();

	el_menu.hidden = view === 'home';
	for (let el_link of document.querySelectorAll('[data-view]')) {
		el_link.classList.toggle('active', el_link.dataset.view === view);
		if (el_link.dataset.view === view) {
			el_link.setAttribute('aria-current', 'page');
		} else {
			el_link.removeAttribute('aria-current');
		}
	}
	for (let el_section of document.querySelectorAll('.view')) {
		el_section.hidden = el_section.id !== view;
	}
	document.querySelector('#panel-heading').hidden = view === 'home';
	document.querySelector('#heading').textContent = UI.text(VIEW_LABELS[view]);
	el_refresh.hidden = !['mcp', 'settings'].includes(view);
	el_refresh.textContent = UI.text(view === 'settings' ? 'panel_check_access' : 'refresh');
	switch (view) {
		case 'twitch':
		case 'telegram':
			await Promise.all([refreshStatus(), Settings.render(view)]);
			break;
		case 'mcp':
			await Promise.all([refreshStatus(), Settings.render('tunnel'), refreshTools()]);
			break;
		case 'console':
			await refreshReports();
			break;
		case 'settings':
			await Promise.all([refreshStatus(), Settings.render()]);
			break;
	}
}

window.addEventListener('hashchange', () => UI.run(showView));
el_refresh.addEventListener('click', () => UI.run(async () => {
	if (currentView() === 'mcp') {
		await Promise.all([refreshStatus(), refreshTools()]);
	} else if (currentView() === 'settings') {
		await refreshStatus(true);
	}
}, el_refresh));
document.querySelector('#close-report').addEventListener('click', () => document.querySelector('#report-detail').close());
document.querySelector('#log-filter').elements.namedItem('day').value = new Date().toISOString().slice(0, 10);
document.querySelector('#log-filter').addEventListener('submit', async event => {
	event.preventDefault();
	offset = 0;
	document.querySelector('#log-scroll').scrollTop = 0;
	await UI.run(refreshReports);
});
for (let [id, step] of [['newer', -PAGE_SIZE], ['older', PAGE_SIZE]]) {
	document.querySelector('#' + id).addEventListener('click', event => UI.run(async () => {
		offset = Math.max(0, offset + step);
		document.querySelector('#log-scroll').scrollTop = 0;
		await refreshReports();
	}, event.currentTarget));
}
await UI.run(showView);

async function poll() {
	if (!document.hidden) {
		await UI.run(async () => {
			let view = currentView();

			if (STATUS_VIEWS.includes(view)) {
				await refreshStatus();
			}
			if (view === 'console' && !offset && !document.querySelector('#log-scroll').scrollTop && !document.querySelector('#report-detail').open) {
				await refreshReports();
			}
		});
	}
	setTimeout(() => {
		poll().catch(error => {
			UI.notice(error.message, true);
			console.error(error);
		});
	}, 10000);
}

setTimeout(() => {
	poll().catch(error => {
		UI.notice(error.message, true);
		console.error(error);
	});
}, 10000);
