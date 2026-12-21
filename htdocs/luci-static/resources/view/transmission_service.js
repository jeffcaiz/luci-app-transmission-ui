// SPDX-License-Identifier: Apache-2.0
'use strict';
'require view';

const zh = document.documentElement.lang.toLowerCase().startsWith('zh');
function t(en, cn) { return zh ? cn : en; }

async function callService(service,fields={}) {
	const res = await fetch(L.url('admin','services','transmission','bridge'), {
		method:'POST', mode:'same-origin', credentials:'same-origin', redirect:'error',
		headers:{'Content-Type':'application/json'},
		body:JSON.stringify({token:L.env.token,request:{...fields,service}})
	});
	if (!res.ok) throw new Error('HTTP '+res.status);
	return res.json();
}

async function connectionForm() {
	const cfg=await callService('connection');
	const source=E('select',{'class':'cbi-input-select',name:'source'},[
		E('option',{value:'auto'},[t('Use OpenWrt settings','使用 OpenWrt 设置')]),
		E('option',{value:'manual'},[t('Enter manually','手动填写')])
	]);
	source.value=cfg.automatic?'auto':'manual';
	const mode=E('select',{'class':'cbi-input-select',name:'mode'},[
		E('option',{value:'none'},[t('None','无需认证')]),
		E('option',{value:'basic'},[t('Username and password','用户名和密码')])
	]);
	mode.value=cfg.mode;
	const port=E('input',{name:'port',type:'number',min:1,max:65535,required:true,value:cfg.port});
	const path=E('input',{name:'path',type:'text',maxlength:256,required:true,value:cfg.path});
	const username=E('input',{name:'username',type:'text',required:true,autocomplete:'off'});
	const password=E('input',{name:'password',type:'password',required:true,autocomplete:'new-password'});
	const save=E('button',{type:'submit','class':'btn cbi-button cbi-button-save'},[t('Save connection','保存连接配置')]);
	const note=E('span',{role:'status'});
	function row(title,input) {
		return E('label',{'class':'cbi-value'},[
			E('span',{'class':'cbi-value-title'},[title]),E('span',{'class':'cbi-value-field'},[input])
		]);
	}
	function sync() {
		port.disabled=path.disabled=source.value==='auto';
		help.hidden=mode.value!=='basic';
		username.disabled=password.disabled=mode.value!=='basic';
		note.textContent='';
	}
	const help=E('p',{},[t('Enter the Transmission username and password each time you save.', '保存时请填写 Transmission 的用户名和密码。')]);
	let manual={port:cfg.port,path:cfg.path};
	source.addEventListener('change',()=>{
		if(source.value==='auto') manual={port:port.value,path:path.value};
		const target=source.value==='auto'?cfg.defaults:manual;
		port.value=target.port;
		path.value=target.path;
		sync();
	});
	mode.addEventListener('change',sync);
	sync();
	const form=E('form',{'class':'cbi-section',style:'margin-top:1.5rem'},[
		E('h3',{},[t('Local connection','本机连接')]),
		E('p',{},[t('These settings only affect how this panel connects to Transmission.','这里只设置面板如何连接本机的 Transmission。')]),
		row(t('Port and path','端口和路径'),source),
		row(t('Port','端口'),port),row(t('Path','路径'),path),
		row(t('Authentication','认证'),mode),
		row(t('Username','用户名'),username),row(t('Password','密码'),password),
		help,save,note
	]);
	form.addEventListener('submit',async ev=>{
		ev.preventDefault();
		save.disabled=true;
		try {
			const fields={automatic:source.value==='auto',mode:mode.value,port:Number(port.value),path:path.value};
			if (mode.value==='basic') Object.assign(fields,{username:username.value,password:password.value});
			const saved=await callService('save_connection',fields);
			cfg.defaults=saved.defaults;
			port.value=saved.port;
			path.value=saved.path;
			username.value=password.value='';
			note.textContent=t('Saved','已保存');
		} catch(e) { note.textContent=t('Could not save. ','保存失败。')+e.message; }
		finally { save.disabled=false; }
	});
	if(cfg.changed) note.textContent=t('The port or path changed. Enter your username and password again.','端口或路径已更改，请重新填写用户名和密码。');
	return form;
}

return view.extend({
	handleSave:null, handleSaveApply:null, handleReset:null,
	render() {
		const host=E('div',{'class':'cbi-map'});
		const writable=L.hasViewPermission();
		const label={
			start:t('Start','启动'),stop:t('Stop','停止'),restart:t('Restart','重启'),
			enable:t('Enable at boot','启用开机启动'),disable:t('Disable at boot','关闭开机启动'),
			status:t('Refresh','刷新')
		};
		async function update(op) {
			if (['stop','restart'].includes(op) &&
			    !confirm(t('Active transfers will be interrupted. Continue?', '正在传输的任务会暂时中断，继续吗？'))) return;
			host.querySelectorAll('button').forEach(b=>{b.disabled=true;});
			try {
				if (op!=='status') {
					await callService(op);
					await new Promise(resolve=>setTimeout(resolve,1200));
				}
				const s=await callService('status');
				const rows=[
					[t('Service status','服务状态'),s.running?t('Running','运行中'):t('Stopped','已停止')],
					[t('Start at boot','开机启动'),s.boot==null?'—':s.boot?t('Enabled','已启用'):t('Disabled','已关闭')],
					[t('Configuration directory','配置目录'),s.dir||'—'],
					[t('Preferences source','参数来源'),s.native?'Transmission · settings.json':'OpenWrt · UCI']
				];
				const actions=writable ? [s.running?'stop':'start',...(s.running?['restart']:[]),
					...(s.boot==null?[]:[s.boot?'disable':'enable']),'status'] : ['status'];
				function button(action) {
					const b=E('button',{type:'button','class':'btn cbi-button','data-action':action,
						click:()=>update(action)},[label[action]]);
					return b;
				}
				host.replaceChildren(
					E('h2',{},['Transmission']),
					E('div',{'class':'cbi-map-descr'},[
						t('Manage the Transmission service here. Open ', '在这里管理 Transmission 服务。打开「'),
						E('a',{href:L.url('admin','services','transmission','downloads')},[_('Downloads')]),
						t(' to manage torrents and preferences.', '」管理下载任务和偏好设置。')
					]),
					E('div',{'class':'cbi-section'},rows.map(([k,v])=>E('div',{'class':'cbi-value'},[
						E('span',{'class':'cbi-value-title'},[k]),E('div',{'class':'cbi-value-field'},[v])
					]))),
					E('div',{'style':'display:flex;gap:.6em;flex-wrap:wrap'},actions.map(button))
				);
				if (s.configure) host.appendChild(await connectionForm());
			} catch (err) {
				host.replaceChildren(E('p',{'class':'alert-message warning'},[
					t('Request failed. ','请求失败。')+err.message]));
			}
		}
		update('status');
		return host;
	}
});
