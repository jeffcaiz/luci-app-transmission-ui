// SPDX-License-Identifier: Apache-2.0
'use strict';
import { readfile, stat } from 'fs';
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

const profile = '/etc/transmission-luci.json';

function validPort(port) {
	return type(port) == 'int' && port >= 1 && port <= 65535;
}

function validPath(path) {
	return type(path) == 'string' && length(path) <= 256 &&
		match(path, /^\/[a-zA-Z0-9_\/.~-]+$/) && index(path,'//') < 0 && index(path,'..') < 0;
}

function defaults() {
	let section = uci.get_first('transmission','transmission');
	let port = +(uci.get('transmission',section,'rpc_port') || '9091');
	let base = uci.get('transmission',section,'rpc_url') || '/transmission/';
	let path = replace(base, /\/+$/, '') + '/rpc';
	return {port:validPort(port) ? port : 9091, path:validPath(path) ? path : '/transmission/rpc'};
}

function privateFile(path) {
	let info = stat(path);
	if (!info || info.uid != 0 || (info.mode & 077) || info.type != 'file')
		die('credentials');
	return readfile(path,8192);
}

function connection() {
	if (!stat(profile)) return { ...defaults(), automatic:true };
	let cfg = json(privateFile(profile));
	if (!validPort(cfg.port) || !validPath(cfg.path)) die('profile');
	if (cfg.automatic) {
		let target = defaults();
		// A different local service must never inherit saved credentials.
		if (cfg.port != target.port || cfg.path != target.path)
			return { ...target, automatic:true, changed:true };
	}
	return cfg;
}

function saveConnection(q) {
	if (type(q.automatic) != 'bool') return false;
	if (q.automatic && q.mode == 'none') {
		if (stat(profile) && !fs.unlink(profile)) die('reset');
		return true;
	}
	if (!validPort(q.port) || !validPath(q.path)) return false;
	let cfg = {port:q.port,path:q.path,automatic:q.automatic};
	if (q.automatic) {
		let target = defaults();
		if (target.port != q.port || target.path != q.path) return false;
	}
	if (q.mode == 'basic') {
		if (type(q.username) != 'string' || type(q.password) != 'string' ||
		    !match(q.username,/^[^:\r\n]{1,128}$/) || length(q.password)>512 || !match(q.password,/^[^\r\n]+$/)) return false;
		cfg.auth = q.username + ':' + q.password;
	} else if (q.mode != 'none') return false;
	let tmp = profile + '.' + time();
	let file = fs.open(tmp,'wx',0600);
	if (!file) die('open');
	let data = sprintf('%J',cfg);
	let written = file.write(data);
	file.close();
	if (written != length(data) || readfile(tmp) != data || !fs.rename(tmp,profile)) {
		fs.unlink(tmp);
		die('save');
	}
	return true;
}

function rpc(body, sid, cfg) {
	let s = net.connect('127.0.0.1', cfg.port, {}, 1500);
	if (!s) die('connect');
	s.setopt(net.SOL_SOCKET, net.SO_RCVTIMEO, {sec: 15});
	s.setopt(net.SOL_SOCKET, net.SO_SNDTIMEO, {sec: 5});
	let msg = 'POST ' + cfg.path + ' HTTP/1.0\r\nHost: 127.0.0.1:' + cfg.port + '\r\nConnection: close\r\n' +
		(cfg.auth ? 'Authorization: Basic ' + b64enc(cfg.auth) + '\r\n' : '') +
		'Content-Type: application/json\r\nContent-Length: ' + length(body) + '\r\n';
	if (type(sid) == 'string' && match(sid, /^[a-zA-Z0-9_-]{1,128}$/))
		msg += 'X-Transmission-Session-Id: ' + sid + '\r\n';
	msg += '\r\n' + body;
	for (let i = 0; i < length(msg); ) {
		let n = s.send(substr(msg, i));
		if (!n || n < 0) die('send');
		i += n;
	}
	let chunks = [], size = 0;
	while (true) {
		let data = s.recv(16384);
		if (data == null) die('timeout');
		if (!length(data)) break;
		size += length(data);
		if (size > 8388608) die('size');
		push(chunks, data);
	}
	s.close();
	let raw = join('', chunks), end = index(raw, '\r\n\r\n');
	if (end < 0) die('response');
	let headers = substr(raw, 0, end);
	let status = +match(headers, /^HTTP\/1\.[01] ([0-9]{3})/)[1];
	if (status == 409) {
		let token = match(headers, /\r\nX-Transmission-Session-Id: *([A-Za-z0-9_-]+)/i);
		if (!token) die('session');
		return {status, sid:token[1]};
	}
	if (status == 204) return {status};
	if (status != 200) die('backend');
	return {status, body:substr(raw,end+4)};
}

// Only fields emitted by the stock init script can survive a UCI restart.
// This map controls persistence, never which ordinary preferences reach RPC.
const flags = split('alt_speed_enabled alt_speed_time_enabled blocklist_enabled dht_enabled download_queue_enabled idle_seeding_limit_enabled incomplete_dir_enabled lpd_enabled peer_port_random_on_start pex_enabled port_forwarding_enabled queue_stalled_enabled rename_partial_files seed_queue_enabled seed_ratio_limited speed_limit_down_enabled speed_limit_up_enabled start_added_torrents utp_enabled', ' ');
const numbers = split('alt_speed_down alt_speed_time_begin alt_speed_time_day alt_speed_time_end alt_speed_up download_queue_size idle_seeding_limit peer_limit_global peer_limit_per_torrent peer_port queue_stalled_minutes seed_queue_size seed_ratio_limit speed_limit_down speed_limit_up', ' ');
const directories = ['download_dir','incomplete_dir','incomplete_dir_enabled'];
const aliases = {seed_ratio_limit:'ratio_limit', seed_ratio_limited:'ratio_limit_enabled'};

function encodePreference(key, value) {
	if (key in flags) return type(value) == 'bool' ? (value ? 'true' : 'false') : null;
	if (key in numbers) {
		if (!(type(value) in ['int','double']) || value < 0) return null;
		let text = sprintf('%J', value);
		return match(text,/^[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$/) ? text : null;
	}
	if (key == 'encryption')
		return ({tolerated:'0',preferred:'1',required:'2'})[value];
	if (key == 'blocklist_url' || key in directories) {
		// The init script interpolates these strings without JSON escaping.
		if (type(value) != 'string' || !length(value) || match(value,/["\\[:cntrl:]]/)) return null;
		if (key in directories && !match(value,/^\/[^/]/)) return null;
		return value;
	}
	return null;
}

function savePreferences(params, sid, cfg) {
	const pkg = 'transmission';
	let lock = fs.open('/var/lock/transmission-luci.lock','a',0600);
	if (!lock || !lock.lock('x')) die('lock');
	let cursor = uciconfig.cursor();
	let section = cursor.get_first(pkg,pkg);
	let sections = 0;
	cursor.foreach(pkg,pkg,()=>{ sections++; });
	if (!section || sections != 1) return {warning:'different'};
	let config = cursor.get_all(pkg,section);
	if (config.config_overwrite in ['0','false','off','no']) return {};
	if (length(cursor.changes(pkg)?.[pkg])) return {warning:'pending'};
	let target = defaults();
	if (cfg.port != target.port || cfg.path != target.path) return {warning:'different'};

	// Read back normalized values after success. Never copy arbitrary RPC fields into UCI.
	let fields = keys(params);
	push(fields,'config_dir');
	let reply = rpc(sprintf('%J',{jsonrpc:'2.0',id:1,method:'session_get',params:{fields}}),sid,cfg);
	let current = json(reply.body).result;
	if (!current || current.config_dir != config.config_dir) return {warning:'different'};
	let changed = false, remount = false, skipped = [];
	for (let key in params) {
		let value = encodePreference(key,current[key]);
		if (value == null) { push(skipped,key); continue; }
		let option = aliases[key] || key;
		if (config[option] === value || (key in numbers && config[option] != null && +config[option] == +value)) continue;
		if (key in directories) {
			// These values become privileged mkdir/chown and jail mounts on startup.
			let grant = ubus.call('session','access',{ubus_rpc_session:ctx.authsession,scope:'uci',object:pkg,'function':'write'});
			if (ctx.authuser != 'root' && !grant?.access) { push(skipped,key); continue; }
			remount = true;
		}
		if (!cursor.set(pkg,section,option,value)) die('set');
		changed = true;
	}
	if (changed && !cursor.commit(pkg)) die('commit');
	return {changed,remount,skipped};
}

function forward(q,sid) {
	let cfg = connection();
	if (cfg.changed) die('endpoint');
	// Stock Web UI sends notifications. Ask the daemon for an acknowledgement
	// before committing, then preserve the caller's no-content response.
	let notify = q.method == 'session_set' && !('id' in q);
	if (notify) q.id = 'luci-save';
	let reply = rpc(sprintf('%J', q),sid,cfg);
	if (q.method == 'session_set' && reply.status == 200 && q.params) {
		try {
			let ack = json(reply.body);
			if (!ack.error && ack.result != null)
				reply.sync = savePreferences(q.params,sid,cfg);
			else if (notify) reply.sync = {warning:'rejected'};
		} catch (e) {
			reply.sync = {warning:'failed'};
		}
	}
	if (notify && reply.status == 200) return {status:204,sync:reply.sync};
	return reply;
}

function serviceStatus() {
	let services = ubus.call('service', 'list', {name:'transmission'});
	let running = false;
	for (let key, instance in services?.transmission?.instances)
		if (instance.running) running = true;
	let rc = ubus.call('rc','list',{name:'transmission',skip_running_check:true});
	let config = uci.get_first('transmission','transmission');
	let dir = uci.get('transmission',config,'config_dir');
	let overwrite = uci.get('transmission',config,'config_overwrite');
	return {running, dir, boot:rc?.transmission?.enabled,
		native:overwrite in ['0','false','off','no']};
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
				push(chunks,data);
			});
			let raw = http.content() || join('',chunks);
			let envelope = json(raw);
			if (envelope?.token !== ctx.authtoken) {
				http.status(403, 'Forbidden');
				return;
			}
			let q = envelope.request;
			if (q?.service == 'status') {
				let state = serviceStatus();
				let grants = ctx.authacl?.['access-group']?.['luci-app-transmission-web-config'];
				state.configure = !!(grants && ('write' in grants) && ('write' in permissions));
				http.write_json(state);
				return;
			}
			if (!('write' in permissions)) {
				http.status(403, 'Forbidden');
				return;
			}
			if (q?.service == 'connection' || q?.service == 'save_connection') {
				let grants = ctx.authacl?.['access-group']?.['luci-app-transmission-web-config'];
				if (!grants || !('write' in grants)) {
					http.status(403, 'Forbidden');
					return;
				}
				if (q.service == 'save_connection' && !saveConnection(q)) {
					http.status(400, 'Bad Request');
					return;
				}
				let cfg = connection();
				http.write_json({port:cfg.port,path:cfg.path,automatic:!!cfg.automatic,
					mode:(cfg.auth || cfg.changed) ? 'basic' : 'none', changed:!!cfg.changed,defaults:defaults()});
				return;
			}
			if (q?.service != null) {
				let op = q.service;
				if (type(op) != 'string' || !(op in ['start','stop','restart','enable','disable'])) {
					http.status(403, 'Forbidden');
					return;
				}
				ubus.call('rc','init',{name:'transmission',action:op});
				if (ubus.error()) die('service');
				http.write_json({ok:true});
				return;
			}
			if (q?.assets === true) {
				let root = '/usr/share/transmission/public_html/';
				http.write_json({ html:readfile(root+'index.html'), js:b64enc(readfile(root+'transmission-app.js')), css:b64enc(readfile(root+'transmission-app.css')) });
				return;
			}
			if (!allowed(q)) {
				http.status(403, 'Forbidden');
				http.write_json({error:'RPC method or option not allowed'});
				return;
			}
			http.write_json(forward(q,envelope.sid));
		}
		catch (e) {
			http.status(502, 'Bad Gateway');
			http.write_json({error:'Check local Transmission listener, credentials and request size'});
		}
	}
};
