// SPDX-License-Identifier: Apache-2.0
'use strict';
'require view';

async function bridge(body, sid) {
	const headers = { 'Content-Type': 'application/json' };
	const res = await fetch(L.url('admin','services','transmission','bridge'), {
		method: 'POST', mode: 'same-origin', credentials: 'same-origin',
		headers, body: JSON.stringify({token:L.env.token, sid, request:JSON.parse(body)}), redirect: 'error', cache: 'no-store'
	});
	if (!res.ok) throw new Error('HTTP ' + res.status);
	return res.json();
}

// Store only display choices. Never expose LuCI cookies or storage to the frame.
const displayKeys = ['display-mode','contrast-mode','filter-mode','sort-direction','sort-mode'];
const storagePrefix = 'luci.transmission.';
function displayPrefs() {
	const pairs=[];
	try {
		for (const key of displayKeys) {
			const value=localStorage.getItem(storagePrefix+key);
			if (/^[a-z-]{1,32}$/.test(value || '')) pairs.push([key,value]);
		}
	} catch {}
	return pairs;
}

// This function runs in an opaque-origin sandbox. No LuCI globals or credentials.
function bootstrap(initial) {
	const pipe = new MessageChannel(), pending = new Map(), prefs = new Map(initial);
	let seq = 0;
	Object.defineProperty(document, 'cookie', {
		get: () => [...prefs].map(([k,v])=>k+'='+v).join('; '),
		set: str => {
			const pair = str.split(';')[0], at = pair.indexOf('=');
			if (at > 0) {
				const key=pair.slice(0,at), value=pair.slice(at+1);
				prefs.set(key,value);
				pipe.port1.postMessage({pref:key,value});
			}
		}
	});
	Object.defineProperty(window,'localStorage',{value:{
		getItem:k=>prefs.get(k)??null, setItem:(k,v)=>prefs.set(k,String(v)), removeItem:k=>prefs.delete(k)
	}});
	pipe.port1.onmessage = ({data}) => {
		const p = pending.get(data.id);
		if (!p) return;
		pending.delete(data.id);
		if (data.error) return p.reject(new Error(data.error));
		const headers = data.sid ? {'X-Transmission-Session-Id':data.sid} : {};
		p.resolve(new Response(data.body??null,{status:data.status,headers}));
	};
	window.fetch = (url, opts) => new Promise((resolve,reject)=>{
		if (url !== '../rpc' || opts?.method !== 'POST') return reject(new Error('Only Transmission RPC is supported'));
		const id = ++seq;
		pending.set(id,{resolve,reject});
		pipe.port1.postMessage({id, body:opts.body, sid:new Headers(opts.headers).get('X-Transmission-Session-Id')});
	});
	parent.postMessage('transmission-ready','*',[pipe.port2]);
}

return view.extend({
	handleSave:null, handleSaveApply:null, handleReset:null,
	render: function() {
		if (!L.hasViewPermission()) {
			const zh = document.documentElement.lang.toLowerCase().startsWith('zh');
			return E('div', { 'class': 'alert-message notice', role: 'status' }, [
				zh ? '当前账号只有查看权限。管理下载需要 Transmission 的写权限。'
				   : _('This account has read-only access. Managing downloads requires Transmission write access.')
			]);
		}
		const box = E('div',{},[_('Loading Transmission…')]);
		const frame = E('iframe',{ title:'Transmission',sandbox:'allow-scripts allow-modals',
			referrerpolicy:'no-referrer',style:'width:100%;height:76vh;min-height:450px;border:0' });
		const warn = E('div',{'class':'alert-message warning',style:'display:none'});
		function fail(e) {
			warn.textContent = _('Transmission request failed.')+' '+e.message;
			warn.style.display='';
		}
		function showSync(sync) {
			if (!sync) return;
			const zh=document.documentElement.lang.toLowerCase().startsWith('zh');
			const text={
				pending:['Pending UCI changes. Preferences were not saved to UCI.','UCI 有未提交的更改，本次偏好未写入 UCI。'],
				different:['The daemon does not match a single UCI configuration. Preferences were not saved to UCI.','当前服务与 UCI 配置无法一一对应，本次偏好未写入 UCI。'],
				failed:['Could not save preferences to UCI. Changes may be lost on restart.','偏好写入 UCI 失败，重启后可能丢失。'],
				rejected:['Transmission rejected the change.','Transmission 拒绝了本次修改。']
			};
			const lines=[];
			if (sync.warning) lines.push(text[sync.warning][+zh]);
			if (sync.skipped?.length) lines.push((zh?'以下设置未写入 UCI：':'Not saved to UCI: ')+sync.skipped.join(', '));
			if (sync.remount) lines.push(zh?'目录已保存。新路径可能需要重启服务才能访问。':'Directories saved. New paths may require a service restart.');
			if (lines.length) {
				warn.textContent=lines.join(' ');
				warn.style.display='';
			}
		}
		function ready(ev) {
			if (ev.source !== frame.contentWindow || ev.origin !== 'null' || ev.data !== 'transmission-ready' || !ev.ports[0]) return;
			window.removeEventListener('message',ready);
			const port = ev.ports[0];
			port.onmessage = async ({data}) => {
				if (displayKeys.includes(data?.pref) && typeof data.value==='string' && /^[a-z-]{1,32}$/.test(data.value)) {
					try { localStorage.setItem(storagePrefix+data.pref,data.value); } catch {}
					return;
				}
				if (!Number.isSafeInteger(data?.id) || typeof data.body !== 'string') return;
				try {
					// The iframe can request daemon RPC only. LuCI service actions belong to the parent.
					const rpc=JSON.parse(data.body);
					if (rpc?.jsonrpc!=='2.0' || typeof rpc.method!=='string' || 'service' in rpc || 'assets' in rpc)
						throw new Error('Invalid Transmission RPC');
					const result = await bridge(data.body,data.sid);
					showSync(result.sync);
					port.postMessage({...result,id:data.id});
				} catch(e) {
					fail(e);
					port.postMessage({id:data.id,error:e.message});
				}
			};
		}
		bridge('{"assets":true}').then(({html,js,css})=>{
			if (!html?.includes('./transmission-app.js') || !js || !css) throw new Error('Unsupported transmission-web assets');
			const policy = "default-src 'none'; script-src 'unsafe-inline' data:; style-src 'unsafe-inline' data:; img-src data: blob:; font-src data:; base-uri 'none'; form-action 'none'";
			frame.srcdoc=html.replace('<head>', '<head><meta http-equiv="Content-Security-Policy" content="'+policy+'"><script>('+bootstrap.toString()+')('+JSON.stringify(displayPrefs())+');</script>')
				.replaceAll('./transmission-app.js','data:text/javascript;base64,'+js)
				.replaceAll('./transmission-app.css','data:text/css;base64,'+css)
				.replace(/<link [^>]*href="\.\/images\/[^>]*>/g,'');
			window.addEventListener('message',ready);
			box.replaceChildren(frame);
		}).catch(e=>{box.replaceChildren();fail(e)});
		return E('div',{},[warn,box]);
	}
});
