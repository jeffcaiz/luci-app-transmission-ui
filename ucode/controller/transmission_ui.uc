// SPDX-License-Identifier: Apache-2.0
'use strict';

import { readfile } from 'fs';
import * as fs from 'fs';
import * as uciconfig from 'uci';
import * as net from 'socket';

const PKG = 'transmission';
const LOCK_PATH = '/var/lock/transmission-ui.lock';
const ASSETS_ROOT = '/usr/share/transmission/public_html/';
const MAX_REQUEST_BYTES = 4 * 1024 * 1024;
const MAX_RESPONSE_BYTES = 8 * 1024 * 1024;
const FALSY_UCI = [null, '', '0', 'false', 'off', 'no'];

const ALLOWED_METHODS = split(
	'session_get session_stats port_test free_space ' +
	'torrent_get torrent_start torrent_start_now torrent_stop ' +
	'torrent_verify torrent_reannounce torrent_remove torrent_add ' +
	'torrent_set torrent_set_location torrent_rename_path ' +
	'queue_move_top queue_move_up queue_move_down queue_move_bottom ' +
	'session_set blocklist_update',
	' '
);

// Only fields emitted by the stock init script can survive a UCI restart.
// This map controls persistence, never which ordinary preferences reach RPC.
const UCI_FLAGS = split(
	'alt_speed_enabled alt_speed_time_enabled blocklist_enabled dht_enabled ' +
	'download_queue_enabled idle_seeding_limit_enabled incomplete_dir_enabled ' +
	'lpd_enabled peer_port_random_on_start pex_enabled port_forwarding_enabled ' +
	'queue_stalled_enabled rename_partial_files seed_queue_enabled ' +
	'seed_ratio_limited speed_limit_down_enabled speed_limit_up_enabled ' +
	'start_added_torrents utp_enabled',
	' '
);
const UCI_NUMBERS = split(
	'alt_speed_down alt_speed_time_begin alt_speed_time_day alt_speed_time_end ' +
	'alt_speed_up download_queue_size idle_seeding_limit peer_limit_global ' +
	'peer_limit_per_torrent peer_port queue_stalled_minutes seed_queue_size ' +
	'seed_ratio_limit speed_limit_down speed_limit_up',
	' '
);
const UCI_DIRECTORIES = ['download_dir', 'incomplete_dir', 'incomplete_dir_enabled'];
const UCI_ALIASES = { seed_ratio_limit: 'ratio_limit', seed_ratio_limited: 'ratio_limit_enabled' };
const LEGACY_KEYS = { seedRatioLimit: 'seed_ratio_limit', seedRatioLimited: 'seed_ratio_limited' };

function normalizeKey(key) {
	return LEGACY_KEYS[key] || replace(key, /-/g, '_');
}

const ERROR_MAP = {
	connect: [503, 'Service Unavailable', 'Cannot connect to local Transmission daemon'],
	auth:    [502, 'Bad Gateway', 'Transmission requires RPC authentication'],
	timeout: [504, 'Gateway Timeout', 'Transmission RPC request timed out'],
	size:    [413, 'Payload Too Large', 'Request or response exceeds size limit']
};

function singleSection(cursor) {
	let section = cursor.get_first(PKG, PKG);
	let count = 0;
	cursor.foreach(PKG, PKG, () => { count++; });
	return count == 1 ? section : null;
}

function withLock(fn) {
	let lock = fs.open(LOCK_PATH, 'a', 0600);
	if (!lock || !lock.lock('x')) die('lock');
	let res = null, err = null;
	try {
		res = fn();
	} catch (e) {
		err = e;
	}
	lock.close();
	if (err) die(err);
	return res;
}

function validPort(port) {
	return type(port) == 'int' && port >= 1 && port <= 65535;
}

function validPath(path) {
	return type(path) == 'string' && length(path) <= 256 &&
		match(path, /^\/[a-zA-Z0-9_\/.~-]+$/) &&
		index(path, '//') < 0 && index(path, '..') < 0;
}

function canAdmin() {
	if (ctx.authuser == 'root') return true;
	let grant = ubus.call('session', 'access', {
		ubus_rpc_session: ctx.authsession,
		scope: 'uci',
		object: PKG,
		'function': 'write'
	});
	return !!grant?.access;
}

// Keep ordinary Transmission preferences under the daemon's control.
// Accepts both Transmission 4.1+ JSON-RPC 2.0 and Transmission 4.0 legacy RPC.
// Returns null when allowed, or an error code ('admin_only' / 'forbidden').
function checkRpc(q) {
	if (type(q) != 'object' || type(q.method) != 'string')
		return 'forbidden';
	let jsonrpc = q.jsonrpc === '2.0';
	if (!jsonrpc && 'jsonrpc' in q)
		return 'forbidden';
	let method = jsonrpc ? q.method : replace(q.method, /-/g, '_');
	if (!(method in ALLOWED_METHODS))
		return 'forbidden';
	let params = jsonrpc ? q.params : q.arguments;
	if (params != null && type(params) != 'object')
		return 'forbidden';
	if (method == 'session_set') {
		for (let key in params) {
			if (match(key, /^(rpc|script)(_|-|$)/i)) return 'forbidden';
			let norm = jsonrpc ? key : normalizeKey(key);
			if ((norm in UCI_DIRECTORIES) && !canAdmin()) return 'admin_only';
		}
	}
	if (method == 'torrent_add' && params?.filename != null) {
		if (type(params.filename) != 'string' ||
		    match(params.filename, /^(magnet:\?|https?:\/\/)/i) == null)
			return 'forbidden';
	}
	return null;
}

function endpoint() {
	let cursor = uciconfig.cursor();
	let section = cursor.get_first(PKG, PKG);
	let port = +(cursor.get(PKG, section, 'rpc_port') || '9091');
	let base = cursor.get(PKG, section, 'rpc_url') || '/transmission/';
	let path = replace(base, /\/+$/, '') + '/rpc';
	return {
		port: validPort(port) ? port : 9091,
		path: validPath(path) ? path : '/transmission/rpc'
	};
}

function rpc(body, sid, cfg) {
	let s = net.connect('127.0.0.1', cfg.port, {}, 1500);
	if (!s) die('connect');
	s.setopt(net.SOL_SOCKET, net.SO_RCVTIMEO, { sec: 15 });
	s.setopt(net.SOL_SOCKET, net.SO_SNDTIMEO, { sec: 5 });

	let msg = 'POST ' + cfg.path + ' HTTP/1.0\r\n' +
		'Host: 127.0.0.1:' + cfg.port + '\r\n' +
		'Connection: close\r\n' +
		'Content-Type: application/json\r\n' +
		'Content-Length: ' + length(body) + '\r\n';
	if (type(sid) == 'string' && match(sid, /^[a-zA-Z0-9_-]{1,128}$/))
		msg += 'X-Transmission-Session-Id: ' + sid + '\r\n';
	msg += '\r\n' + body;

	for (let i = 0; i < length(msg); ) {
		let n = s.send(substr(msg, i));
		if (!n || n < 0) { s.close(); die('send'); }
		i += n;
	}

	let chunks = [], size = 0;
	while (true) {
		let data = s.recv(16384);
		if (data == null) { s.close(); die('timeout'); }
		if (!length(data)) break;
		size += length(data);
		if (size > MAX_RESPONSE_BYTES) { s.close(); die('size'); }
		push(chunks, data);
	}
	s.close();

	let raw = join('', chunks);
	let end = index(raw, '\r\n\r\n');
	if (end < 0) die('response');

	let headers = substr(raw, 0, end);
	let m = match(headers, /^HTTP\/1\.[01] ([0-9]{3})/);
	if (!m) die('response');

	let status = +m[1];
	if (status == 409) {
		let token = match(headers, /\r\nX-Transmission-Session-Id: *([A-Za-z0-9_-]+)/i);
		if (!token) die('session');
		return { status, sid: token[1] };
	}
	if (status == 401) die('auth');
	if (status == 204) return { status };
	if (status != 200) die('backend');
	return { status, body: substr(raw, end + 4) };
}

function encodePreference(key, value) {
	if (key in UCI_FLAGS)
		return type(value) == 'bool' ? (value ? 'true' : 'false') : null;
	if (key in UCI_NUMBERS) {
		if (!(type(value) in ['int', 'double']) || value < 0) return null;
		let text = sprintf('%J', value);
		return match(text, /^[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$/) ? text : null;
	}
	if (key == 'encryption')
		return ({ tolerated: '0', preferred: '1', required: '2' })[value];
	if (key == 'blocklist_url' || key in UCI_DIRECTORIES) {
		// The init script interpolates these strings without JSON escaping.
		if (type(value) != 'string' || !length(value) || match(value, /["\\[:cntrl:]]/))
			return null;
		if (key in UCI_DIRECTORIES && !match(value, /^\/[^/]/))
			return null;
		return value;
	}
	return null;
}

function savePreferences(params, sid, cfg, jsonrpc) {
	return withLock(() => {
		let cursor = uciconfig.cursor();
		let section = singleSection(cursor);
		if (!section) return { warning: 'different' };

		let config = cursor.get_all(PKG, section);
		if (config.config_overwrite in ['0', 'false', 'off', 'no']) return {};
		if (length(cursor.changes(PKG)?.[PKG])) return { warning: 'pending' };

		// Read back normalized values after success. Never copy arbitrary RPC fields into UCI.
		let fields = keys(params);
		let dirField = jsonrpc ? 'config_dir' : 'config-dir';
		push(fields, dirField);
		let req = jsonrpc
			? { jsonrpc: '2.0', id: 1, method: 'session_get', params: { fields } }
			: { method: 'session-get', arguments: { fields } };
		let reply = rpc(sprintf('%J', req), sid, cfg);
		let parsed = json(reply.body);
		let current = jsonrpc ? parsed.result : parsed.arguments;
		if (!current || current[dirField] != config.config_dir)
			return { warning: 'different' };

		let changed = false, remount = false, skipped = [];
		for (let rawKey in params) {
			let key = jsonrpc ? rawKey : normalizeKey(rawKey);
			let value = encodePreference(key, current[rawKey]);
			if (value == null) { push(skipped, rawKey); continue; }

			let option = UCI_ALIASES[key] || key;
			if (config[option] === value || (key in UCI_NUMBERS && config[option] != null && +config[option] == +value))
				continue;

			if (key in UCI_DIRECTORIES) {
				// These values become privileged mkdir/chown and jail mounts on startup.
				if (!canAdmin()) { push(skipped, rawKey); continue; }
				remount = true;
			}
			if (!cursor.set(PKG, section, option, value)) die('set');
			changed = true;
		}
		if (changed && !cursor.commit(PKG)) die('commit');
		return { changed, remount, skipped };
	});
}

function forward(q, sid) {
	let cfg = endpoint();
	let jsonrpc = q.jsonrpc === '2.0';
	let method = jsonrpc ? q.method : replace(q.method, /-/g, '_');
	let params = jsonrpc ? q.params : q.arguments;
	// Stock 4.1 Web UI sends JSON-RPC notifications. Ask for an acknowledgement
	// before committing, then preserve the caller's no-content response.
	let notify = jsonrpc && method == 'session_set' && !('id' in q);
	if (notify) q.id = 'luci-save';

	let reply = rpc(sprintf('%J', q), sid, cfg);
	if (method == 'session_set' && reply.status == 200 && params) {
		try {
			let ack = json(reply.body);
			let ok = jsonrpc ? (!ack.error && ack.result != null) : (ack.result == 'success');
			if (ok)
				reply.sync = savePreferences(params, sid, cfg, jsonrpc);
			else if (notify)
				reply.sync = { warning: 'rejected' };
		} catch (e) {
			reply.sync = { warning: 'failed' };
		}
	}
	if (notify && reply.status == 200)
		return { status: 204, sync: reply.sync };
	return reply;
}

function readSettings(cursor, section) {
	let c = section ? (cursor.get_all(PKG, section) || {}) : {};
	return {
		config_dir:    c.config_dir || '',
		user:          c.user || '',
		group:         c.group || '',
		umask:         c.umask != null ? '' + c.umask : '',
		cache_size_mb: c.cache_size_mb != null ? '' + c.cache_size_mb : '',
		preallocation: c.preallocation != null ? '' + c.preallocation : ''
	};
}

function serviceStatus() {
	let services = ubus.call('service', 'list', { name: PKG });
	let running = false;
	for (let key, instance in services?.transmission?.instances)
		if (instance.running) running = true;

	let cursor = uciconfig.cursor();
	let section = singleSection(cursor);
	let first = section || cursor.get_first(PKG, PKG);
	let enabled = first ? !(cursor.get(PKG, first, 'enabled') in FALSY_UCI) : false;

	return {
		running,
		enabled,
		single_section: section != null,
		settings: readSettings(cursor, first)
	};
}

function validateSettings(q) {
	if (type(q.config_dir) != 'string' || !length(q.config_dir) ||
	    !match(q.config_dir, /^\/[^/]/) || match(q.config_dir, /["\\[:cntrl:]]/))
		return { error: 'invalid', field: 'config_dir', status: 400 };

	let updates = { config_dir: q.config_dir };
	for (let key in ['user', 'group']) {
		let v = q[key] != null ? q[key] : '';
		if (type(v) != 'string' || (length(v) && !match(v, /^[a-zA-Z0-9_.-]{1,64}$/)))
			return { error: 'invalid', field: key, status: 400 };
		updates[key] = v;
	}

	let umask = q.umask != null ? q.umask : '';
	if (type(umask) != 'string' || (length(umask) && (!match(umask, /^[0-9]{1,3}$/) || +umask > 511)))
		return { error: 'invalid', field: 'umask', status: 400 };
	updates.umask = umask;

	let cache = q.cache_size_mb != null ? q.cache_size_mb : '';
	if (type(cache) != 'string' || (length(cache) && (!match(cache, /^[0-9]{1,4}$/) || +cache > 4096)))
		return { error: 'invalid', field: 'cache_size_mb', status: 400 };
	updates.cache_size_mb = cache;

	let prealloc = q.preallocation != null ? q.preallocation : '';
	if (type(prealloc) != 'string' || !(prealloc in ['', '0', '1', '2']))
		return { error: 'invalid', field: 'preallocation', status: 400 };
	updates.preallocation = prealloc;

	return { updates };
}

function saveSettings(q) {
	return withLock(() => {
		let cursor = uciconfig.cursor();
		let section = singleSection(cursor);
		if (!section) return { error: 'different', status: 400 };
		if (length(cursor.changes(PKG)?.[PKG])) return { error: 'pending', status: 409 };

		let check = validateSettings(q);
		if (check.error) return check;

		let current = cursor.get_all(PKG, section) || {};
		let changed = false;
		for (let key, val in check.updates) {
			let prev = current[key] != null ? '' + current[key] : '';
			if (prev === val) continue;
			let ok = val === ''
				? cursor.delete(PKG, section, key)
				: cursor.set(PKG, section, key, val);
			if (!ok) die('set');
			changed = true;
		}
		if (changed && !cursor.commit(PKG)) die('commit');
		return { ok: true, changed, settings: readSettings(cursor, section) };
	});
}

function ensureEnabled() {
	if (!canAdmin()) return;
	let cursor = uciconfig.cursor();
	let section = singleSection(cursor);
	if (!section || length(cursor.changes(PKG)?.[PKG])) return;
	if (cursor.get(PKG, section, 'enabled') in FALSY_UCI) {
		if (cursor.set(PKG, section, 'enabled', '1'))
			cursor.commit(PKG);
	}
}

function sendError(err) {
	let raw = (err && err.message != null) ? ('' + err.message) : ('' + err);
	let code = match(raw, /^([a-z]+)/)?.[1] || 'backend';
	let entry = ERROR_MAP[code] || [502, 'Bad Gateway', 'Transmission RPC request failed'];
	http.status(entry[0], entry[1]);
	http.write_json({ code, error: entry[2] });
}

function readEnvelope() {
	let chunks = [], total = 0;
	http.setfilehandler((meta, data, eof) => {
		if (eof) return;
		total += length(data);
		if (total > MAX_REQUEST_BYTES) die('size');
		push(chunks, data);
	});
	return json(http.content() || join('', chunks));
}

function handleService(q) {
	if (q.service == 'status') {
		let state = serviceStatus();
		state.can_admin = canAdmin();
		http.write_json(state);
		return;
	}
	if (!canAdmin()) {
		http.status(403, 'Forbidden');
		return;
	}
	if (q.service == 'save_settings') {
		let res = saveSettings(q);
		if (res.status)
			http.status(res.status, res.status == 409 ? 'Conflict' : 'Bad Request');
		http.write_json(res);
		return;
	}
	if (type(q.service) != 'string' || !(q.service in ['start', 'stop', 'restart'])) {
		http.status(403, 'Forbidden');
		return;
	}
	if (q.service == 'start') ensureEnabled();
	ubus.call('rc', 'init', { name: PKG, action: q.service });
	if (ubus.error()) die('service');
	http.write_json({ ok: true });
}

return {
	request: function() {
		http.header('Cache-Control', 'no-store');
		http.prepare_content('application/json');

		let permissions = ctx.authacl?.['access-group']?.['luci-app-transmission-ui'];
		let authorized = ctx.authsession && ctx.authtoken && ('write' in permissions);
		if (!authorized || http.getenv('REQUEST_METHOD') != 'POST' || http.getenv('CONTENT_TYPE') != 'application/json') {
			http.status(403, 'Forbidden');
			return;
		}

		try {
			let envelope = readEnvelope();
			if (envelope?.token !== ctx.authtoken) {
				http.status(403, 'Forbidden');
				return;
			}

			let q = envelope.request;
			if (q?.service != null) {
				handleService(q);
				return;
			}
			if (q?.assets === true) {
				http.write_json({
					html: readfile(ASSETS_ROOT + 'index.html'),
					js:   b64enc(readfile(ASSETS_ROOT + 'transmission-app.js')),
					css:  b64enc(readfile(ASSETS_ROOT + 'transmission-app.css'))
				});
				return;
			}
			let deny = checkRpc(q);
			if (deny) {
				http.status(403, 'Forbidden');
				http.write_json({
					code: deny,
					error: deny == 'admin_only'
						? 'Changing download directories requires administrator permissions'
						: 'RPC method or option not allowed'
				});
				return;
			}
			http.write_json(forward(q, envelope.sid));
		} catch (e) {
			sendError(e);
		}
	}
};
