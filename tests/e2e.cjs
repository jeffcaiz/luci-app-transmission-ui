// SPDX-License-Identifier: Apache-2.0
// Only use against the ephemeral local fixture. Never add a task to a live router.
const { chromium } = require('playwright-core');
const assert = require('node:assert/strict');
const base = 'http://127.0.0.1:18981/cgi-bin/luci/admin/services';
const url = base + '/transmission-ui';
const stockUrl = base + '/transmission';

(async () => {
	const browser = await chromium.launch({ channel: 'chrome', headless: true });
	try {
		const page = await browser.newPage();
		const role = process.argv.includes('--stock') ? 'root' : (process.argv[2] || 'root');
		const isZh = process.argv.includes('--zh');
		const isAuthErr = process.argv.includes('--auth-error');
		const isCoexist = process.argv.includes('--coexist');
		console.log('Testing', role, process.argv.slice(3).join(' '));
		page.setDefaultTimeout(9000);
		await page.goto(process.argv.includes('--stock') ? stockUrl : url);
		await page.locator('#luci_username').fill(role);
		await page.locator('#luci_password').fill(process.env.TEST_PASSWORD);

		if (role === 'unrelated') {
			await page.request.post(url, { form: { luci_username: role, luci_password: process.env.TEST_PASSWORD } });
			assert.ok((await page.context().cookies(url)).some(c => c.name === 'sysauth_http'));
			for (const part of ['/downloads', '/service', '/bridge']) {
				const res = await page.request.get(url + part);
				assert.equal(res.status(), 403);
			}
			return console.log('PASS no Transmission access');
		}

		await Promise.all([page.waitForNavigation(), page.locator('#luci_password').press('Enter')]);
		if (process.argv.includes('--stock')) {
			await page.locator('#topmenu a[href$="/services/transmission"]').waitFor({ state: 'attached' });
			assert.equal(await page.locator('#topmenu a[href$="/services/transmission-ui"]').count(), 0);
			await page.getByText('Transmission daemon is a simple bittorrent client', { exact: false }).first().waitFor();
			return console.log('PASS stock menu');
		}

		await page.locator('#topmenu a[href$="/services/transmission-ui"]').waitFor({ state: 'attached' });
		assert.equal(await page.locator('#topmenu a[href$="/services/transmission-ui"]').count(), 1);
		assert.equal(await page.locator('#tabmenu li.active a[href$="/downloads"]').count(), 1);

		if (isCoexist) {
			assert.equal(await page.locator('#topmenu a[href$="/services/transmission"]').count(), 1);
			await page.goto(stockUrl);
			await page.getByText('Transmission daemon is a simple bittorrent client', { exact: false }).first().waitFor();
			return console.log('PASS independent coexistence with official luci-app-transmission');
		}

		if (isZh) {
			const menuTitle = (await page.locator('#topmenu a[href$="/services/transmission-ui"]').innerText()).trim();
			const dlTab = (await page.locator('#tabmenu a[href$="/downloads"]').innerText()).trim();
			const svcTab = (await page.locator('#tabmenu a[href$="/service"]').innerText()).trim();
			assert.equal(menuTitle, 'Transmission 界面');
			assert.equal(dlTab, '下载');
			assert.equal(svcTab, '服务');
			console.log('PASS LuCI native zh-cn menu:', menuTitle, '|', dlTab, svcTab);
		}

		if (isAuthErr) {
			const token = await page.evaluate(() => L.env.token);
			const res = await page.request.post(url + '/bridge', {
				data: { token, request: { id: 1, jsonrpc: '2.0', method: 'session_get' } }
			});
			assert.equal(res.status(), 502);
			const body = await res.json();
			assert.equal(body.code, 'auth');
			return console.log('PASS 401 auth error reported cleanly');
		}

		await page.locator('#tabmenu a[href$="/service"]').click();
		const probes = [];
		page.on('request', r => {
			if (r.url().endsWith('/bridge') && r.frame().url().endsWith('/service') && r.postDataJSON()?.request?.method)
				probes.push(r.url());
		});

		await page.locator('#view [data-action="status"]').waitFor();
		const hint = page.locator('#view .cbi-map-descr');
		assert.match(await hint.innerText(), isZh ? /管理下载任务和偏好设置/ : /manage torrents and preferences/);
		assert.equal(await hint.locator('a').getAttribute('href'), new URL(url).pathname + '/downloads');
		console.log('PASS service hint', await hint.innerText());

		// No boot autostart buttons and no legacy RPC connection form
		assert.equal(await page.locator('#view [data-action="enable"],#view [data-action="disable"]').count(), 0);
		assert.equal(await page.locator('#view [name="port"],#view [name="password"]').count(), 0);

		if (role === 'root') {
			const form = page.locator('#view form');
			await form.locator('[name="config_dir"]').waitFor();
			assert.equal(await form.locator('[name="config_dir"]').inputValue(), '/tmp/tr-main');
			if (isZh) {
				await form.getByText('服务设置', { exact: true }).waitFor();
				await form.getByText('任务数据目录', { exact: true }).waitFor();
			}
			await form.locator('details summary').click();
			await form.locator('[name="umask"]').selectOption('2');
			await form.locator('[name="cache_size_mb"]').fill('8');
			await form.locator('[name="preallocation"]').selectOption('1');
			const save = page.waitForResponse(r => r.url().endsWith('/bridge') && r.request().postData().includes('save_settings'));
			await form.locator('[type="submit"]').click();
			const response = await save;
			assert.equal(response.status(), 200);
			const saved = await response.json();
			assert.equal(saved.ok, true);
			assert.equal(saved.changed, true);
			await form.getByText(isZh ? '已保存' : 'Saved', { exact: false }).waitFor();
			console.log('PASS daemon settings saved to UCI');
		} else {
			assert.equal(await page.locator('#view form').count(), 0);
		}

		const accessToken = await page.evaluate(() => L.env.token);
		const badSettings = await page.request.post(url + '/bridge', {
			data: { token: accessToken, request: { service: 'save_settings', config_dir: 'relative/path' } }
		});
		assert.equal(badSettings.status(), role === 'root' ? 400 : 403);

		const blocked = await page.request.post(url + '/bridge', {
			data: { token: accessToken, request: { service: role === 'viewer' ? 'stop' : 'enable' } }
		});
		assert.equal(blocked.status(), 403);

		if (role === 'viewer')
			assert.equal(await page.locator('#view button').count(), 1);
		assert.deepEqual(probes, []);
		console.log('PASS standalone default tab, status and controls without RPC probes');

		let bridgeCalls = 0;
		page.on('request', r => { if (r.url().endsWith('/bridge')) bridgeCalls++; });
		await hint.locator('a').click();

		if (role === 'viewer') {
			await page.getByText('Managing downloads requires Transmission write access.', { exact: false }).waitFor();
			assert.equal(bridgeCalls, 0);
			assert.equal(await page.locator('iframe[title="Transmission"]').count(), 0);
			const token = await page.evaluate(() => L.env.token);
			assert.ok(token);
			for (const request of [{ assets: true }, { id: 1, jsonrpc: '2.0', method: 'session_get' }]) {
				const res = await page.request.post(url + '/bridge', { data: { token, request } });
				assert.equal(res.status(), 403);
			}
			return console.log('PASS read-only notice and backend protection');
		}

		const frame = page.frameLocator('iframe[title="Transmission"]');
		await frame.locator('#toolbar-open').waitFor();
		assert.equal(await page.frames().find(f => f.url() === 'about:srcdoc').evaluate(() => self.origin), 'null');
		console.log('PASS sandbox and single login');

		await page.frames().find(f => f.url() === 'about:srcdoc').evaluate(() => { document.cookie = 'display-mode=compact'; });
		await page.waitForFunction(() => localStorage.getItem('luci.transmission-ui.display-mode') === 'compact');
		await page.reload();
		await frame.locator('#toolbar-open').waitFor();
		assert.match(await page.frames().find(f => f.url() === 'about:srcdoc').evaluate(() => document.cookie), /display-mode=compact/);
		console.log('PASS isolated browser display settings');

		async function rpc(method, params = {}, bad = false) {
			return page.evaluate(async ({ method, params, bad }) => {
				const body = { token: bad ? 'invalid' : L.env.token, request: { id: 1, jsonrpc: '2.0', method, params } };
				for (let i = 0; i < 2; i++) {
					const r = await fetch(location.pathname.replace(/downloads$/, 'bridge'), {
						method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body)
					});
					if (r.status !== 200) return r.status;
					const data = await r.json();
					if (data.status === 409) { body.sid = data.sid; continue; }
					return { ...JSON.parse(data.body), sync: data.sync };
				}
			}, { method, params, bad });
		}

		assert.equal(await rpc('session_get', {}, true), 403);
		assert.equal(await rpc('session_set', { rpc_enabled: false }), 403);
		assert.equal(await rpc('session_close'), 403);
		const initial = await rpc('session_get');
		assert.match(initial.result.version, /^4\.1/);
		assert.equal(await rpc('session_set', { script_torrent_done_enabled: true }), 403);
		assert.equal(initial.result.config_dir, role === 'writer' ? '/tmp/tr' : '/tmp/tr-main');
		console.log('PASS backend', initial.result.config_dir);

		if (process.argv.includes('--pending') || process.argv.includes('--native')) {
			const pending = process.argv.includes('--pending');
			const result = await rpc('session_set', { speed_limit_up: pending ? 121 : 122 });
			assert.deepEqual(result.sync, pending ? { warning: 'pending' } : {});
			console.log('PASS', pending ? 'pending UCI protected' : 'native mode unchanged');
			return;
		}

		const changed = await rpc('session_set', {
			download_dir: '/tmp/tr/downloads',
			incomplete_dir: '/tmp/tr/partial',
			incomplete_dir_enabled: true,
			lpd_enabled: false,
			peer_port: 45124,
			port_forwarding_enabled: false
		});
		if (role === 'writer') {
			assert.equal(changed.sync.changed, true, JSON.stringify(changed.sync));
			assert.ok(changed.sync.skipped.includes('download_dir'));
		} else {
			assert.equal(changed.sync.remount, true, JSON.stringify(changed.sync));
			assert.deepEqual(changed.sync.skipped, []);
		}
		const dirs = (await rpc('session_get')).result;
		assert.equal(dirs.download_dir, '/tmp/tr/downloads');
		assert.equal(dirs.incomplete_dir, '/tmp/tr/partial');
		assert.equal(dirs.incomplete_dir_enabled, true);
		assert.equal(dirs.peer_port, 45124);
		console.log('PASS directories and peer port');

		await rpc('session_set', { seed_ratio_limit: 3, seed_ratio_limited: true });
		const ratio = (await rpc('session_get')).result;
		assert.equal(ratio.seed_ratio_limit, 3);
		assert.equal(ratio.seed_ratio_limited, true);
		await rpc('session_set', {
			seed_ratio_limit: initial.result.seed_ratio_limit,
			seed_ratio_limited: initial.result.seed_ratio_limited
		});
		console.log('PASS share ratio round trip');

		if (isZh) {
			// Verify Transmission 4.0 legacy RPC compatibility (hyphenated/camelCase fields)
			async function legacyRpc(request) {
				return page.evaluate(async ({ request }) => {
					const body = { token: L.env.token, request };
					for (let i = 0; i < 2; i++) {
						const r = await fetch(location.pathname.replace(/downloads$/, 'bridge'), {
							method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body)
						});
						if (r.status !== 200) return r.status;
						const data = await r.json();
						if (data.status === 409) { body.sid = data.sid; continue; }
						return { ...JSON.parse(data.body), sync: data.sync };
					}
				}, { request });
			}
			assert.equal(await legacyRpc({ method: 'session-set', arguments: { 'rpc-enabled': false } }), 403);
			assert.equal(await legacyRpc({ method: 'session-set', arguments: { 'script-torrent-done-enabled': true } }), 403);
			assert.equal(await legacyRpc({ method: 'session-close' }), 403);
			const legGet = await legacyRpc({ method: 'session-get', arguments: { fields: ['config-dir'] } });
			assert.equal(legGet.result, 'success');
			assert.equal(legGet.arguments['config-dir'], '/tmp/tr-main');
			const legSet = await legacyRpc({ method: 'session-set', arguments: { 'speed-limit-down': 555, seedRatioLimit: 2.5, seedRatioLimited: true } });
			assert.equal(legSet.result, 'success');
			assert.equal(legSet.sync.changed, true, JSON.stringify(legSet.sync));
			console.log('PASS Transmission 4.0 legacy RPC and UCI write-back');

			const web = page.frames().find(f => f.url() === 'about:srcdoc');
			const res = await web.evaluate(async () => {
				let sid = '';
				for (let i = 0; i < 2; i++) {
					const response = await fetch('../rpc', {
						method: 'POST',
						headers: { 'X-Transmission-Session-Id': sid },
						body: JSON.stringify({
							jsonrpc: '2.0',
							method: 'session_set',
							params: { seed_ratio_limit: 3.5, seed_ratio_limited: true, speed_limit_down: 761, encryption: 'required' }
						})
					});
					if (response.status !== 409) return response.status;
					sid = response.headers.get('X-Transmission-Session-Id');
				}
			});
			assert.equal(res, 204);
			const same = await rpc('session_set', { speed_limit_down: 761 });
			assert.equal(same.sync.changed, false, JSON.stringify(same));
			console.log('PASS stock notification semantics and unchanged value');
		}

		const name = 'fixture-' + Date.now() + '.bin';
		const torrent = Buffer.from('d7:comment120000:' + 'x'.repeat(120000) + '4:infod6:lengthi16384e4:name' + name.length + ':' + name + '12:piece lengthi16384e6:pieces20:abcdefghijklmnopqrst7:privatei1eee');
		await frame.locator('#toolbar-open').click();
		await frame.locator('input[type=file]').setInputFiles({
			name: name + '.torrent',
			mimeType: 'application/x-bittorrent',
			buffer: torrent
		});
		await frame.locator('#auto-start-check').uncheck();
		await frame.getByText('Add', { exact: true }).last().click();
		await frame.getByText(name, { exact: true }).first().waitFor();
		const tasks = (await rpc('torrent_get', { fields: ['id', 'name', 'status'] })).result.torrents;
		const task = tasks.find(t => t.name === name);
		assert.equal(task.status, 0);
		console.log('PASS upload private paused fixture and render torrent');

		await rpc('torrent_remove', { ids: [task.id], delete_local_data: false });
		assert.equal((await rpc('torrent_get', { ids: [task.id], fields: ['id'] })).result.torrents.length, 0);

		const jar = await page.context().cookies(url);
		const saved = await page.evaluate(() => L.env.token);
		await page.goto(new URL('/cgi-bin/luci/admin/logout', url).href);
		const after = await page.request.post(url + '/bridge', {
			headers: { Cookie: jar.map(c => c.name + '=' + c.value).join('; ') },
			data: { token: saved, assets: true }
		});
		assert.equal(after.status(), 403);
		console.log('PASS removal and old session denied after logout');
	} finally {
		await browser.close();
	}
})().catch(e => { console.error(e); process.exitCode = 1; });
