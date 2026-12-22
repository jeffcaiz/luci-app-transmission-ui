#!/usr/bin/env node
// SPDX-License-Identifier: Apache-2.0
// Compile a gettext .po file into an OpenWrt LuCI .lmo binary catalog.
'use strict';
const fs = require('node:fs');
const path = require('node:path');

function sfhHash(buf) {
	const len = buf.length;
	if (len <= 0) return 0;
	let hash = len >>> 0;
	const rem = len & 3;
	let off = 0;
	for (let n = len >>> 2; n > 0; n--) {
		hash = (hash + (buf[off] | (buf[off + 1] << 8))) >>> 0;
		const tmp = ((((buf[off + 2] | (buf[off + 3] << 8)) << 11) >>> 0) ^ hash) >>> 0;
		hash = (((hash << 16) >>> 0) ^ tmp) >>> 0;
		off += 4;
		hash = (hash + (hash >>> 11)) >>> 0;
	}
	const s8 = b => (b > 127 ? b - 256 : b);
	if (rem === 3) {
		hash = (hash + (buf[off] | (buf[off + 1] << 8))) >>> 0;
		hash = (hash ^ ((hash << 16) >>> 0)) >>> 0;
		hash = (hash ^ ((s8(buf[off + 2]) << 18) >>> 0)) >>> 0;
		hash = (hash + (hash >>> 11)) >>> 0;
	} else if (rem === 2) {
		hash = (hash + (buf[off] | (buf[off + 1] << 8))) >>> 0;
		hash = (hash ^ ((hash << 11) >>> 0)) >>> 0;
		hash = (hash + (hash >>> 17)) >>> 0;
	} else if (rem === 1) {
		hash = (hash + s8(buf[off])) >>> 0;
		hash = (hash ^ ((hash << 10) >>> 0)) >>> 0;
		hash = (hash + (hash >>> 1)) >>> 0;
	}
	hash = (hash ^ ((hash << 3) >>> 0)) >>> 0;
	hash = (hash + (hash >>> 5)) >>> 0;
	hash = (hash ^ ((hash << 4) >>> 0)) >>> 0;
	hash = (hash + (hash >>> 17)) >>> 0;
	hash = (hash ^ ((hash << 25) >>> 0)) >>> 0;
	hash = (hash + (hash >>> 6)) >>> 0;
	return hash >>> 0;
}

function unquote(s) {
	return JSON.parse(s);
}

function parsePo(text) {
	const entries = [];
	let mode = null, msgid = '', msgstr = '';
	function flush() {
		if (msgid && msgstr) entries.push([msgid, msgstr]);
		msgid = '';
		msgstr = '';
		mode = null;
	}
	for (const raw of text.split(/\r?\n/)) {
		const line = raw.trim();
		if (!line || line.startsWith('#')) {
			if (!line) flush();
			continue;
		}
		if (line.startsWith('msgid ')) {
			flush();
			mode = 'id';
			msgid = unquote(line.slice(6).trim());
		} else if (line.startsWith('msgstr ')) {
			mode = 'str';
			msgstr = unquote(line.slice(7).trim());
		} else if (line.startsWith('"')) {
			if (mode === 'id') msgid += unquote(line);
			else if (mode === 'str') msgstr += unquote(line);
		}
	}
	flush();
	return entries;
}

function buildLmo(entries) {
	const chunks = [];
	const index = [];
	let offset = 0;
	for (const [k, v] of entries) {
		const kb = Buffer.from(k, 'utf8');
		const vb = Buffer.from(v, 'utf8');
		const pad = (4 - (vb.length % 4)) % 4;
		chunks.push(vb);
		if (pad) chunks.push(Buffer.alloc(pad));
		index.push({
			keyId: sfhHash(kb),
			valId: sfhHash(vb),
			offset,
			length: vb.length
		});
		offset += vb.length + pad;
	}
	index.sort((a, b) => a.keyId - b.keyId);
	const table = Buffer.alloc(index.length * 16 + 4);
	let pos = 0;
	for (const row of index) {
		table.writeUInt32BE(row.keyId, pos); pos += 4;
		table.writeUInt32BE(row.valId, pos); pos += 4;
		table.writeUInt32BE(row.offset, pos); pos += 4;
		table.writeUInt32BE(row.length, pos); pos += 4;
	}
	table.writeUInt32BE(offset, pos);
	return Buffer.concat([...chunks, table]);
}

const [, , src, dst] = process.argv;
if (!src || !dst) {
	console.error('Usage: node tools/po2lmo.cjs <input.po> <output.lmo>');
	process.exit(1);
}
const entries = parsePo(fs.readFileSync(src, 'utf8'));
fs.mkdirSync(path.dirname(dst), { recursive: true });
fs.writeFileSync(dst, buildLmo(entries));
console.log(`Compiled ${entries.length} strings -> ${dst}`);
