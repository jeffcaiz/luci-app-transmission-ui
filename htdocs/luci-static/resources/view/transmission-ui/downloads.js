// SPDX-License-Identifier: Apache-2.0
'use strict';
'require view';

// Store only display choices. Never expose LuCI cookies or storage to the frame.
const DISPLAY_KEYS = ['display-mode', 'contrast-mode', 'filter-mode', 'sort-direction', 'sort-mode'];
const STORAGE_PREFIX = 'luci.transmission-ui.';
const FRAME_CSP = "default-src 'none'; script-src 'unsafe-inline' data:; style-src 'unsafe-inline' data:; img-src data: blob:; font-src data:; base-uri 'none'; form-action 'none'";

async function bridge(body, sid) {
	const res = await fetch(L.url('admin', 'services', 'transmission-ui', 'bridge'), {
		method: 'POST',
		mode: 'same-origin',
		credentials: 'same-origin',
		headers: { 'Content-Type': 'application/json' },
		body: JSON.stringify({ token: L.env.token, sid, request: JSON.parse(body) }),
		redirect: 'error',
		cache: 'no-store'
	});
	let data = null;
	try { data = await res.json(); } catch {}
	if (!res.ok) {
		const err = new Error(data?.error || ('HTTP ' + res.status));
		err.code = data?.code;
		err.status = res.status;
		throw err;
	}
	return data;
}

function displayPrefs() {
	const pairs = [];
	try {
		for (const key of DISPLAY_KEYS) {
			const value = localStorage.getItem(STORAGE_PREFIX + key);
			if (/^[a-z-]{1,32}$/.test(value || '')) pairs.push([key, value]);
		}
	} catch {}
	return pairs;
}

// This function runs in an opaque-origin sandbox. No LuCI globals or credentials.
function bootstrap(initial) {
	const pipe = new MessageChannel(), pending = new Map(), prefs = new Map(initial);
	let seq = 0;
	Object.defineProperty(document, 'cookie', {
		get: () => [...prefs].map(([k, v]) => k + '=' + v).join('; '),
		set: str => {
			const pair = str.split(';')[0], at = pair.indexOf('=');
			if (at > 0) {
				const key = pair.slice(0, at), value = pair.slice(at + 1);
				prefs.set(key, value);
				pipe.port1.postMessage({ pref: key, value });
			}
		}
	});
	Object.defineProperty(window, 'localStorage', {
		value: {
			getItem: k => prefs.get(k) ?? null,
			setItem: (k, v) => prefs.set(k, String(v)),
			removeItem: k => prefs.delete(k)
		}
	});
	pipe.port1.onmessage = ({ data }) => {
		const p = pending.get(data.id);
		if (!p) return;
		pending.delete(data.id);
		if (data.error) return p.reject(new Error(data.error));
		const headers = data.sid ? { 'X-Transmission-Session-Id': data.sid } : {};
		p.resolve(new Response(data.body ?? null, { status: data.status, headers }));
	};
	window.fetch = (url, opts) => new Promise((resolve, reject) => {
		if (url !== '../rpc' || opts?.method !== 'POST')
			return reject(new Error('Only Transmission RPC is supported'));
		const id = ++seq;
		pending.set(id, { resolve, reject });
		pipe.port1.postMessage({
			id,
			body: opts.body,
			sid: new Headers(opts.headers).get('X-Transmission-Session-Id')
		});
	});
	parent.postMessage('transmission-ready', '*', [pipe.port2]);
}

function rpcErrorMessage(err) {
	const messages = {
		connect:    _('Cannot connect to local Transmission daemon. Check that the service is running on 127.0.0.1.'),
		auth:       _('Transmission requires RPC authentication. Disable RPC authentication on 127.0.0.1 to use this panel.'),
		timeout:    _('Transmission RPC request timed out.'),
		size:       _('Request or response exceeds size limit.'),
		admin_only: _('Changing download directories requires administrator permissions.')
	};
	return messages[err.code] || (_('Transmission request failed.') + ' ' + err.message);
}

function syncWarningMessage(sync) {
	if (!sync) return '';
	const warnings = {
		pending:   _('There are unsaved router configuration changes. Preferences will not persist after a restart.'),
		different: _('The running Transmission instance does not match router settings. Preferences will not persist after a restart.'),
		failed:    _('Could not save preferences to router settings. Changes may be lost on restart.'),
		rejected:  _('Transmission rejected the change.')
	};
	const lines = [];
	if (sync.warning && warnings[sync.warning]) lines.push(warnings[sync.warning]);
	if (sync.skipped?.length) lines.push(_('Temporary only (resets on restart): %s').replace('%s', sync.skipped.join(', ')));
	if (sync.remount) lines.push(_('Directories saved. New paths may require a service restart.'));
	return lines.join(' ');
}

function buildSrcdoc({ html, js, css }) {
	if (!html?.includes('./transmission-app.js') || !js || !css)
		throw new Error('Unsupported transmission-web assets');
	const inject = `<head><meta http-equiv="Content-Security-Policy" content="${FRAME_CSP}">` +
		`<script>(${bootstrap.toString()})(${JSON.stringify(displayPrefs())});</script>`;
	return html
		.replace('<head>', inject)
		.replaceAll('./transmission-app.js', 'data:text/javascript;base64,' + js)
		.replaceAll('./transmission-app.css', 'data:text/css;base64,' + css)
		.replace(/<link [^>]*href="\.\/images\/[^>]*>/g, '');
}

function attachFrameBridge(frame, onError, onSync) {
	function onReady(ev) {
		if (ev.source !== frame.contentWindow || ev.origin !== 'null' ||
		    ev.data !== 'transmission-ready' || !ev.ports[0])
			return;
		window.removeEventListener('message', onReady);

		const port = ev.ports[0];
		port.onmessage = async ({ data }) => {
			if (DISPLAY_KEYS.includes(data?.pref) && typeof data.value === 'string' && /^[a-z-]{1,32}$/.test(data.value)) {
				try { localStorage.setItem(STORAGE_PREFIX + data.pref, data.value); } catch {}
				return;
			}
			if (!Number.isSafeInteger(data?.id) || typeof data.body !== 'string')
				return;

			try {
				// The iframe can request daemon RPC only. LuCI service actions belong to the parent.
				const rpc = JSON.parse(data.body);
				const validProto = rpc?.jsonrpc === '2.0' || (!('jsonrpc' in (rpc || {})) && (rpc?.arguments == null || typeof rpc.arguments === 'object'));
				if (!validProto || typeof rpc.method !== 'string' || 'service' in rpc || 'assets' in rpc)
					throw new Error('Invalid Transmission RPC');
				const result = await bridge(data.body, data.sid);
				onSync(result.sync);
				port.postMessage({ ...result, id: data.id });
			} catch (err) {
				onError(err);
				port.postMessage({ id: data.id, error: err.message });
			}
		};
	}
	window.addEventListener('message', onReady);
}

function fitFrame(frame) {
	const top = frame.getBoundingClientRect().top;
	if (top > 0)
		frame.style.height = Math.max(480, Math.floor(window.innerHeight - top - 24)) + 'px';
}

return view.extend({
	handleSave: null,
	handleSaveApply: null,
	handleReset: null,

	render() {
		const box = E('div', {}, [_('Loading Transmission…')]);
		const frame = E('iframe', {
			title: 'Transmission',
			sandbox: 'allow-scripts allow-modals',
			referrerpolicy: 'no-referrer',
			style: 'width:100%;height:76vh;min-height:480px;border:0;display:block'
		});
		const warnText = E('span');
		const warn = E('div', {
			'class': 'alert-message warning',
			style: 'display:none;align-items:center;justify-content:space-between;gap:.75em'
		}, [
			warnText,
			E('button', {
				type: 'button',
				'class': 'btn cbi-button cbi-button-neutral',
				style: 'padding:0 .6em;line-height:1.6',
				'aria-label': _('Dismiss'),
				click: () => { warn.style.display = 'none'; }
			}, ['×'])
		]);

		function showWarn(text) {
			if (!text) return;
			warnText.textContent = text;
			warn.style.display = 'flex';
		}

		Promise.all([
			bridge('{"service":"status"}'),
			bridge('{"assets":true}')
		]).then(([status, assets]) => {
			if (!status?.running) {
				const items = [E('p', {}, [_('Transmission is currently stopped.')])];
				if (status?.can_admin) {
					items.push(E('a', {
						'class': 'btn cbi-button cbi-button-action',
						href: L.url('admin', 'services', 'transmission-ui', 'service')
					}, [_('Open Service')]));
				}
				box.replaceChildren(E('div', { 'class': 'alert-message notice' }, items));
				return;
			}
			frame.srcdoc = buildSrcdoc(assets);
			attachFrameBridge(frame, err => showWarn(rpcErrorMessage(err)), sync => showWarn(syncWarningMessage(sync)));
			box.replaceChildren(frame);
			fitFrame(frame);
			window.addEventListener('resize', () => fitFrame(frame));
		}).catch(err => {
			box.replaceChildren();
			showWarn(rpcErrorMessage(err));
		});

		return E('div', {}, [warn, box]);
	}
});
