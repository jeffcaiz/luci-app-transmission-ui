// SPDX-License-Identifier: Apache-2.0
'use strict';
import { readfile } from 'fs';
import * as fs from 'fs';
import * as uciconfig from 'uci';
import * as net from 'socket';

const methods = split('session_get session_stats port_test free_space torrent_get torrent_start torrent_start_now torrent_stop torrent_verify torrent_reannounce torrent_remove torrent_add torrent_set torrent_set_location torrent_rename_path queue_move_top queue_move_up queue_move_down queue_move_bottom session_set blocklist_update', ' ');

// Keep ordinary Transmission preferences under the daemon's control.
function allowed(q) {
	if (type(q) != 'object' || q.jsonrpc !== '2.0' || !(q.method in methods))
		return false;
	if (q.params != null && type(q.params) != 'object') return false;
	if (q.method == 'session_set')
		for (let key in q.params)
			if (match(key, /^(rpc|script)(_|-|$)/i)) return false;
	if (q.method == 'torrent_add' && q.params?.filename != null)
		return type(q.params.filename) == 'string' && match(q.params.filename, /^(magnet:\?|https?:\/\/)/i) != null;
	return true;
}

function validPort(port) {
	return type(port) == 'int' && port >= 1 && port <= 65535;
}

function validPath(path) {
	return type(path) == 'string' && length(path) <= 256 &&
		match(path, /^\/[a-zA-Z0-9_\/.~-]+$/) && index(path, '//') < 0 && index(path, '..') < 0;
}

function endpoint() {
	let cursor = uciconfig.cursor();
	let section = cursor.get_first('transmission', 'transmission');
	let port = +(cursor.get('transmission', section, 'rpc_port') || '9091');
	let base = cursor.get('transmission', section, 'rpc_url') || '/transmission/';
	let path = replace(base, /\/+$/, '') + '/rpc';
	return { port: validPort(port) ? port : 9091, path: validPath(path) ? path : '/transmission/rpc' };
}

function canWriteUci() {
	if (ctx.authuser == 'root') return true;
	let grant = ubus.call('session', 'access', {
		ubus_rpc_session: ctx.authsession,
		scope: 'uci',
		object: 'transmission',
		'function': 'write'
	});
	return !!grant?.access;
}

function rpc(body, sid, cfg) {
	let s = net.connect('127.0.0.1', cfg.port, {}, 1500);
	if (!s) die('connect');
	s.setopt(net.SOL_SOCKET, net.SO_RCVTIMEO, { sec: 15 });
	s.setopt(net.SOL_SOCKET, net.SO_SNDTIMEO, { sec: 5 });
	let msg = 'POST ' + cfg.path + ' HTTP/1.0\r\nHost: 127.0.0.1:' + cfg.port + '\r\nConnection: close\r\n' +
		'Content-Type: application/json\r\nContent-Length: ' + length(body) + '\r\n';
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
		if (size > 8388608) { s.close(); die('size'); }
		push(chunks, data);
	}
	s.close();
	let raw = join('', chunks), end = index(raw, '\r\n\r\n');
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

// Only fields emitted by the stock init script can survive a UCI restart.
// This map controls persistence, never which ordinary preferences reach RPC.
const flags = split('alt_speed_enabled alt_speed_time_enabled blocklist_enabled dht_enabled download_queue_enabled idle_seeding_limit_enabled incomplete_dir_enabled lpd_enabled peer_port_random_on_start pex_enabled port_forwarding_enabled queue_stalled_enabled rename_partial_files seed_queue_enabled seed_ratio_limited speed_limit_down_enabled speed_limit_up_enabled start_added_torrents utp_enabled', ' ');
const numbers = split('alt_speed_down alt_speed_time_begin alt_speed_time_day alt_speed_time_end alt_speed_up download_queue_size idle_seeding_limit peer_limit_global peer_limit_per_torrent peer_port queue_stalled_minutes seed_queue_size seed_ratio_limit speed_limit_down speed_limit_up', ' ');
const directories = ['download_dir', 'incomplete_dir', 'incomplete_dir_enabled'];
const aliases = { seed_ratio_limit: 'ratio_limit', seed_ratio_limited: 'ratio_limit_enabled' };

function encodePreference(key, value) {
	if (key in flags) return type(value) == 'bool' ? (value ? 'true' : 'false') : null;
	if (key in numbers) {
		if (!(type(value) in ['int', 'double']) || value < 0) return null;
		let text = sprintf('%J', value);
		return match(text, /^[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$/) ? text : null;
	}
	if (key == 'encryption')
		return ({ tolerated: '0', preferred: '1', required: '2' })[value];
	if (key == 'blocklist_url' || key in directories) {
		// The init script interpolates these strings without JSON escaping.
		if (type(value) != 'string' || !length(value) || match(value, /["\\[:cntrl:]]/)) return null;
		if (key in directories && !match(value, /^\/[^/]/)) return null;
		return value;
	}
	return null;
}

function savePreferences(params, sid, cfg) {
	const pkg = 'transmission';
	let lock = fs.open('/var/lock/transmission-luci.lock', 'a', 0600);
	if (!lock || !lock.lock('x')) die('lock');
	let res = null, err = null;
	try {
		let cursor = uciconfig.cursor();
		let section = cursor.get_first(pkg, pkg);
		let sections = 0;
		cursor.foreach(pkg, pkg, () => { sections++; });
		if (!section || sections != 1) { res = { warning: 'different' }; }
		else {
			let config = cursor.get_all(pkg, section);
			if (config.config_overwrite in ['0', 'false', 'off', 'no']) { res = {}; }
			else if (length(cursor.changes(pkg)?.[pkg])) { res = { warning: 'pending' }; }
			else {
				// Read back normalized values after success. Never copy arbitrary RPC fields into UCI.
				let fields = keys(params);
				push(fields, 'config_dir');
				let reply = rpc(sprintf('%J', { jsonrpc: '2.0', id: 1, method: 'session_get', params: { fields } }), sid, cfg);
				let current = json(reply.body).result;
				if (!current || current.config_dir != config.config_dir) { res = { warning: 'different' }; }
				else {
					let changed = false, remount = false, skipped = [];
					for (let key in params) {
						let value = encodePreference(key, current[key]);
						if (value == null) { push(skipped, key); continue; }
						let option = aliases[key] || key;
						if (config[option] === value || (key in numbers && config[option] != null && +config[option] == +value)) continue;
						if (key in directories) {
							// These values become privileged mkdir/chown and jail mounts on startup.
							if (!canWriteUci()) { push(skipped, key); continue; }
							remount = true;
						}
						if (!cursor.set(pkg, section, option, value)) die('set');
						changed = true;
					}
					if (changed && !cursor.commit(pkg)) die('commit');
					res = { changed, remount, skipped };
				}
			}
		}
	} catch (e) {
		err = e;
	}
	lock.close();
	if (err) die(err);
	return res;
}

function forward(q, sid) {
	let cfg = endpoint();
	// Stock Web UI sends notifications. Ask the daemon for an acknowledgement
	// before committing, then preserve the caller's no-content response.
	let notify = q.method == 'session_set' && !('id' in q);
	if (notify) q.id = 'luci-save';
	let reply = rpc(sprintf('%J', q), sid, cfg);
	if (q.method == 'session_set' && reply.status == 200 && q.params) {
		try {
			let ack = json(reply.body);
			if (!ack.error && ack.result != null)
				reply.sync = savePreferences(q.params, sid, cfg);
			else if (notify) reply.sync = { warning: 'rejected' };
		} catch (e) {
			reply.sync = { warning: 'failed' };
		}
	}
	if (notify && reply.status == 200) return { status: 204, sync: reply.sync };
	return reply;
}

function readSettings(cursor, section) {
	let c = section ? (cursor.get_all('transmission', section) || {}) : {};
	return {
		config_dir: c.config_dir || '',
		user: c.user || '',
		group: c.group || '',
		umask: c.umask != null ? '' + c.umask : '',
		cache_size_mb: c.cache_size_mb != null ? '' + c.cache_size_mb : '',
		preallocation: c.preallocation != null ? '' + c.preallocation : ''
	};
}

function serviceStatus() {
	let services = ubus.call('service', 'list', { name: 'transmission' });
	let running = false;
	for (let key, instance in services?.transmission?.instances)
		if (instance.running) running = true;
	let cursor = uciconfig.cursor();
	let section = cursor.get_first('transmission', 'transmission');
	let sections = 0;
	cursor.foreach('transmission', 'transmission', () => { sections++; });
	let enabled = section ? !(cursor.get('transmission', section, 'enabled') in [null, '', '0', 'false', 'off', 'no']) : false;
	return {
		running,
		enabled,
		single_section: sections == 1,
		settings: readSettings(cursor, section)
	};
}

function saveSettings(q) {
	const pkg = 'transmission';
	let lock = fs.open('/var/lock/transmission-luci.lock', 'a', 0600);
	if (!lock || !lock.lock('x')) die('lock');
	let res = null, err = null;
	try {
		let cursor = uciconfig.cursor();
		let section = cursor.get_first(pkg, pkg);
		let sections = 0;
		cursor.foreach(pkg, pkg, () => { sections++; });
		if (!section || sections != 1) { res = { error: 'different', status: 400 }; }
		else if (length(cursor.changes(pkg)?.[pkg])) { res = { error: 'pending', status: 409 }; }
		else {
			let updates = {};
			let valid = true;
			if (type(q.config_dir) != 'string' || !length(q.config_dir) ||
			    !match(q.config_dir, /^\/[^/]/) || match(q.config_dir, /["\\[:cntrl:]]/)) {
				res = { error: 'invalid', field: 'config_dir', status: 400 };
				valid = false;
			}
			if (valid) {
				updates.config_dir = q.config_dir;
				for (let key in ['user', 'group']) {
					let v = q[key] != null ? q[key] : '';
					if (type(v) != 'string' || (length(v) && !match(v, /^[a-zA-Z0-9_.-]{1,64}$/))) {
						res = { error: 'invalid', field: key, status: 400 };
						valid = false;
						break;
					}
					updates[key] = v;
				}
			}
			if (valid) {
				let umask = q.umask != null ? q.umask : '';
				if (type(umask) != 'string' || (length(umask) && (!match(umask, /^[0-9]{1,3}$/) || +umask > 511))) {
					res = { error: 'invalid', field: 'umask', status: 400 };
					valid = false;
				} else {
					updates.umask = umask;
				}
			}
			if (valid) {
				let cache = q.cache_size_mb != null ? q.cache_size_mb : '';
				if (type(cache) != 'string' || (length(cache) && (!match(cache, /^[0-9]{1,4}$/) || +cache > 4096))) {
					res = { error: 'invalid', field: 'cache_size_mb', status: 400 };
					valid = false;
				} else {
					updates.cache_size_mb = cache;
				}
			}
			if (valid) {
				let prealloc = q.preallocation != null ? q.preallocation : '';
				if (type(prealloc) != 'string' || !(prealloc in ['', '0', '1', '2'])) {
					res = { error: 'invalid', field: 'preallocation', status: 400 };
					valid = false;
				} else {
					updates.preallocation = prealloc;
				}
			}
			if (valid) {
				let current = cursor.get_all(pkg, section) || {};
				let changed = false;
				for (let key, val in updates) {
					let prev = current[key] != null ? '' + current[key] : '';
					if (prev === val) continue;
					if (val === '') {
						if (!cursor.delete(pkg, section, key)) die('set');
					} else {
						if (!cursor.set(pkg, section, key, val)) die('set');
					}
					changed = true;
				}
				if (changed && !cursor.commit(pkg)) die('commit');
				res = { ok: true, changed, settings: readSettings(cursor, section) };
			}
		}
	} catch (e) {
		err = e;
	}
	lock.close();
	if (err) die(err);
	return res;
}

function ensureEnabled() {
	if (!canWriteUci()) return;
	const pkg = 'transmission';
	let cursor = uciconfig.cursor();
	let section = cursor.get_first(pkg, pkg);
	let sections = 0;
	cursor.foreach(pkg, pkg, () => { sections++; });
	if (!section || sections != 1) return;
	if (length(cursor.changes(pkg)?.[pkg])) return;
	let en = cursor.get(pkg, section, 'enabled');
	if (en in [null, '', '0', 'false', 'off', 'no']) {
		if (cursor.set(pkg, section, 'enabled', '1'))
			cursor.commit(pkg);
	}
}

function sendError(err) {
	let raw = (err && err.message != null) ? ('' + err.message) : ('' + err);
	let code = match(raw, /^([a-z]+)/)?.[1] || 'backend';
	if (code == 'connect') {
		http.status(503, 'Service Unavailable');
		http.write_json({ code, error: 'Cannot connect to local Transmission daemon' });
	} else if (code == 'auth') {
		http.status(502, 'Bad Gateway');
		http.write_json({ code, error: 'Transmission requires RPC authentication' });
	} else if (code == 'timeout') {
		http.status(504, 'Gateway Timeout');
		http.write_json({ code, error: 'Transmission RPC request timed out' });
	} else if (code == 'size') {
		http.status(413, 'Payload Too Large');
		http.write_json({ code, error: 'Request or response exceeds size limit' });
	} else {
		http.status(502, 'Bad Gateway');
		http.write_json({ code, error: 'Transmission RPC request failed' });
	}
}

return {
	request: function() {
		http.header('Cache-Control', 'no-store');
		http.prepare_content('application/json');
		let permissions = ctx.authacl?.['access-group']?.['luci-app-transmission-web'];
		if (!ctx.authsession || !ctx.authtoken || !('write' in permissions || 'read' in permissions) ||
		    http.getenv('REQUEST_METHOD') != 'POST' ||
		    http.getenv('CONTENT_TYPE') != 'application/json') {
			http.status(403, 'Forbidden');
			return;
		}
		try {
			let chunks = [], total = 0;
			http.setfilehandler((meta, data, eof) => {
				if (eof) return;
				total += length(data);
				if (total > 4194304) die('size');
				push(chunks, data);
			});
			let raw = http.content() || join('', chunks);
			let envelope = json(raw);
			if (envelope?.token !== ctx.authtoken) {
				http.status(403, 'Forbidden');
				return;
			}
			let q = envelope.request;
			if (q?.service == 'status') {
				let state = serviceStatus();
				state.can_config = ('write' in permissions) && canWriteUci();
				http.write_json(state);
				return;
			}
			if (!('write' in permissions)) {
				http.status(403, 'Forbidden');
				return;
			}
			if (q?.service == 'save_settings') {
				if (!canWriteUci()) {
					http.status(403, 'Forbidden');
					return;
				}
				let res = saveSettings(q);
				if (res.status) {
					http.status(res.status, res.status == 409 ? 'Conflict' : 'Bad Request');
					http.write_json(res);
					return;
				}
				http.write_json(res);
				return;
			}
			if (q?.service != null) {
				let op = q.service;
				if (type(op) != 'string' || !(op in ['start', 'stop', 'restart'])) {
					http.status(403, 'Forbidden');
					return;
				}
				if (op == 'start') ensureEnabled();
				ubus.call('rc', 'init', { name: 'transmission', action: op });
				if (ubus.error()) die('service');
				http.write_json({ ok: true });
				return;
			}
			if (q?.assets === true) {
				let root = '/usr/share/transmission/public_html/';
				http.write_json({
					html: readfile(root + 'index.html'),
					js: b64enc(readfile(root + 'transmission-app.js')),
					css: b64enc(readfile(root + 'transmission-app.css'))
				});
				return;
			}
			if (!allowed(q)) {
				http.status(403, 'Forbidden');
				http.write_json({ error: 'RPC method or option not allowed' });
				return;
			}
			http.write_json(forward(q, envelope.sid));
		} catch (e) {
			sendError(e);
		}
	}
};
