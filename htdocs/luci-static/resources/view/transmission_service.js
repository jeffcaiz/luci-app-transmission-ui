// SPDX-License-Identifier: Apache-2.0
'use strict';
'require view';

async function callService(service, fields = {}) {
	const res = await fetch(L.url('admin', 'services', 'transmission', 'bridge'), {
		method: 'POST',
		mode: 'same-origin',
		credentials: 'same-origin',
		redirect: 'error',
		cache: 'no-store',
		headers: { 'Content-Type': 'application/json' },
		body: JSON.stringify({ token: L.env.token, request: { ...fields, service } })
	});
	let data = null;
	try { data = await res.json(); } catch {}
	if (!res.ok) {
		const err = new Error(data?.error || ('HTTP ' + res.status));
		err.code = data?.error || data?.code;
		err.field = data?.field;
		err.status = res.status;
		throw err;
	}
	return data;
}

function row(title, field, descr) {
	const children = [field];
	if (descr) children.push(E('div', { 'class': 'cbi-value-description' }, [descr]));
	return E('div', { 'class': 'cbi-value' }, [
		E('label', { 'class': 'cbi-value-title' }, [title]),
		E('div', { 'class': 'cbi-value-field' }, children)
	]);
}

return view.extend({
	handleSave: null,
	handleSaveApply: null,
	handleReset: null,

	render() {
		const writable = L.hasViewPermission();
		const statusBadge = E('strong', {}, [_('Loading…')]);
		const actionBar = E('div', { style: 'display:flex;gap:.5em;flex-wrap:wrap;align-items:center' });
		const banner = E('div', { 'class': 'alert-message warning', style: 'display:none' });
		const settingsHost = E('div');
		let lastState = null;

		function showBanner(msg) {
			if (!msg) {
				banner.style.display = 'none';
				banner.textContent = '';
				return;
			}
			banner.textContent = msg;
			banner.style.display = '';
		}

		function setBusy(busy) {
			actionBar.querySelectorAll('button').forEach(b => { b.disabled = busy; });
		}

		function renderStatus(state) {
			lastState = state;
			statusBadge.textContent = state.running ? _('Running') : _('Stopped');
			statusBadge.style.color = state.running ? '#2e7d32' : '#9e2a2b';

			const buttons = [];
			function addBtn(action, label, cls) {
				buttons.push(E('button', {
					type: 'button',
					'class': 'btn cbi-button ' + cls,
					'data-action': action,
					click: () => runAction(action)
				}, [label]));
			}

			if (writable) {
				if (state.running) {
					addBtn('restart', _('Restart'), 'cbi-button-apply');
					addBtn('stop', _('Stop'), 'cbi-button-negative');
				} else {
					addBtn('start', _('Start'), 'cbi-button-action');
				}
			}
			addBtn('status', _('Refresh'), 'cbi-button-neutral');
			actionBar.replaceChildren(...buttons);
		}

		function renderSettings(state) {
			if (!state.single_section) {
				settingsHost.replaceChildren();
				return;
			}
			const cfg = state.settings || {};
			const editable = !!state.can_config;

			if (!editable) {
				settingsHost.replaceChildren(
					E('div', { 'class': 'cbi-section' }, [
						E('h3', {}, [_('Daemon settings')]),
						row(_('Data directory'), E('span', {}, [cfg.config_dir || '—']))
					])
				);
				return;
			}

			const configDir = E('input', {
				type: 'text', name: 'config_dir', 'class': 'cbi-input-text',
				required: true, value: cfg.config_dir || '', placeholder: '/tmp/transmission'
			});
			const curUmask = cfg.umask || '';
			const defaultUmaskVal = (curUmask === '' || curUmask === '18') ? curUmask : '18';
			const umaskOptions = [
				[defaultUmaskVal, _('Default (022)')],
				['2', _('Group read/write (002)')],
				['0', _('All read/write (000)')]
			];
			if (curUmask && !umaskOptions.some(([v]) => v === curUmask))
				umaskOptions.push([curUmask, _('Custom (%s)').replace('%s', curUmask)]);
			const umask = E('select', { name: 'umask', 'class': 'cbi-input-select' },
				umaskOptions.map(([v, label]) => E('option', { value: v }, [label]))
			);
			umask.value = curUmask;

			const user = E('input', {
				type: 'text', name: 'user', 'class': 'cbi-input-text',
				value: cfg.user || '', placeholder: 'transmission'
			});
			const group = E('input', {
				type: 'text', name: 'group', 'class': 'cbi-input-text',
				value: cfg.group || '', placeholder: 'transmission'
			});
			const cacheSize = E('input', {
				type: 'number', name: 'cache_size_mb', 'class': 'cbi-input-text',
				min: 0, max: 4096, value: cfg.cache_size_mb || '', placeholder: '4'
			});
			const preallocation = E('select', { name: 'preallocation', 'class': 'cbi-input-select' }, [
				E('option', { value: '' }, [_('Default')]),
				E('option', { value: '0' }, [_('Off')]),
				E('option', { value: '1' }, [_('Fast')]),
				E('option', { value: '2' }, [_('Full')])
			]);
			preallocation.value = cfg.preallocation || '';

			const advanced = E('details', { style: 'margin-top:.75em' }, [
				E('summary', { style: 'cursor:pointer;font-weight:600;padding:.4em 0' }, [_('Advanced settings')]),
				row(_('Memory cache (MB)'), cacheSize),
				row(_('Disk preallocation'), preallocation),
				row(_('Run as user'), user),
				row(_('Run as group'), group),
				row(_('File permissions'), umask)
			]);

			const saveBtn = E('button', { type: 'submit', 'class': 'btn cbi-button cbi-button-save' }, [_('Save')]);
			const note = E('span', { role: 'status', style: 'margin-left:.75em' });

			const form = E('form', { 'class': 'cbi-section' }, [
				E('h3', {}, [_('Daemon settings')]),
				row(
					_('Data directory'),
					configDir,
					_('Stores torrent files and download progress. Point this to persistent storage, otherwise tasks are lost on reboot.')
				),
				advanced,
				E('div', { 'class': 'cbi-page-actions' }, [saveBtn, note])
			]);

			form.addEventListener('submit', async ev => {
				ev.preventDefault();
				saveBtn.disabled = true;
				note.textContent = '';
				try {
					const res = await callService('save_settings', {
						config_dir: configDir.value.trim(),
						user: user.value.trim(),
						group: group.value.trim(),
						umask: umask.value,
						cache_size_mb: cacheSize.value.trim(),
						preallocation: preallocation.value
					});
					if (res.changed) {
						note.textContent = lastState?.running
							? _('Saved. Restart Transmission to apply changes.')
							: _('Saved.');
					} else {
						note.textContent = _('No changes.');
					}
				} catch (err) {
					const msgs = {
						pending: _('Pending UCI changes. Save or revert them before editing here.'),
						invalid: _('Invalid value.'),
						different: _('Multiple or missing Transmission UCI sections.')
					};
					note.textContent = msgs[err.code] || (_('Save failed.') + ' ' + err.message);
				} finally {
					saveBtn.disabled = false;
				}
			});

			settingsHost.replaceChildren(form);
		}

		async function pollStatus(expectedRunning) {
			let state = await callService('status');
			if (expectedRunning == null) return state;
			for (let i = 0; i < 10 && state.running !== expectedRunning; i++) {
				await new Promise(r => setTimeout(r, 400));
				state = await callService('status');
			}
			return state;
		}

		async function runAction(op) {
			if ((op === 'stop' || op === 'restart') &&
			    !confirm(_('Active transfers will be interrupted. Continue?')))
				return;
			setBusy(true);
			showBanner('');
			try {
				if (op !== 'status') {
					await callService(op);
					await new Promise(r => setTimeout(r, 400));
				}
				const expected = op === 'start' || op === 'restart' ? true : (op === 'stop' ? false : null);
				const state = await pollStatus(expected);
				renderStatus(state);
				if (!settingsHost.childElementCount || op === 'status')
					renderSettings(state);
			} catch (err) {
				showBanner(_('Request failed.') + ' ' + err.message);
			} finally {
				setBusy(false);
			}
		}

		const descrParts = _('Manage the Transmission service here. Open %s to manage torrents and preferences.').split('%s');
		const root = E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, ['Transmission']),
			E('div', { 'class': 'cbi-map-descr' }, [
				descrParts[0],
				E('a', { href: L.url('admin', 'services', 'transmission', 'downloads') }, [_('Downloads')]),
				descrParts[1] || ''
			]),
			banner,
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [_('Service status')]),
				row(_('Status'), statusBadge),
				row(_('Actions'), actionBar)
			]),
			settingsHost
		]);

		runAction('status');
		return root;
	}
});
