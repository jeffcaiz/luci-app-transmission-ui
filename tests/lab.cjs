// SPDX-License-Identifier: Apache-2.0
// Only use against the ephemeral local fixture. Never add a task to a live router.
const { chromium } = require('playwright-core');
const assert = require('node:assert/strict');
const url = 'http://127.0.0.1:18981/cgi-bin/luci/admin/services/transmission';
(async () => {
 const browser = await chromium.launch({channel:'chrome',headless:true});
 try {
  const page = await browser.newPage();
  const role = process.argv.includes('--stock') ? 'root' : (process.argv[2] || 'root');
  console.log('Testing', role);
  page.setDefaultTimeout(9000);
  await page.goto(url);
  await page.locator('#luci_username').fill(role);
  await page.locator('#luci_password').fill(process.env.LAB_PASSWORD);
  if (role==='unrelated') {
   await page.request.post(url,{form:{luci_username:role,luci_password:process.env.LAB_PASSWORD}});
   assert.ok((await page.context().cookies(url)).some(c=>c.name==='sysauth_http'));
   for (const part of ['/downloads','/settings','/bridge']) {
    const res=await page.request.get(url+part);
    assert.equal(res.status(),403);
   }
   return console.log('PASS no Transmission access');
  }
  await Promise.all([page.waitForNavigation(),page.locator('#luci_password').press('Enter')]);
  await page.locator('#topmenu a[href$="/services/transmission"]').waitFor({state:'attached'});
  assert.equal(await page.locator('#topmenu a[href$="/services/transmission"]').count(),1);
  if (process.argv.includes('--stock')) {
   await page.getByText('Transmission daemon is a simple bittorrent client',{exact:false}).first().waitFor();
   assert.equal(await page.locator('#tabmenu a[href$="/downloads"]').count(),0);
   return console.log('PASS stock menu');
  }
  assert.equal(await page.locator('#tabmenu li.active a[href$="/downloads"]').count(),1);
  if(role==='root') await page.addInitScript(()=>{
   new MutationObserver((_,observer)=>{
    if(document.documentElement){document.documentElement.lang='zh-Hans';observer.disconnect();}
   }).observe(document,{childList:true});
  });
  await page.locator('#tabmenu a[href$="/settings"]').click();
  const probes=[];
  page.on('request',r=>{
   if(r.url().endsWith('/bridge') && r.frame().url().endsWith('/settings') && r.postDataJSON()?.request?.method) probes.push(r.url());
  });
  await page.getByText(process.argv.includes('--reset')?'/tmp/tr-basic':'/tmp/tr',{exact:true}).waitFor();
  const hint=page.locator('#view .cbi-map-descr');
  assert.match(await hint.innerText(),role==='root'?/管理下载任务和偏好设置/:/manage torrents and preferences/);
  assert.equal(await hint.locator('a').getAttribute('href'),new URL(url).pathname+'/downloads');
  console.log('PASS service hint',await hint.innerText());
  if(role==='root') await page.locator('#view input[name=port]').waitFor();
  assert.equal(await page.locator('#view input').count(),role==='root'?4:0);
  if(role==='root') {
   const form=page.locator('#view form');
   const source=form.locator('select[name=source]');
   const mode=form.locator('select[name=mode]');
   const reset=process.argv.includes('--reset');
   if(!reset) {
    assert.equal(await form.locator('[name=port]').inputValue(),'19091');
    assert.equal(await form.locator('[name=path]').inputValue(),'/custom/rpc');
   }
   await source.selectOption(reset?'auto':'manual');
   await mode.selectOption('basic');
   if(!reset) {
    await form.locator('[name=port]').fill('9091');
    await form.locator('[name=path]').fill('/transmission/rpc');
   }
   await form.locator('[name=username]').fill('transmission');
   await form.locator('[name=password]').fill('fixture');
   const save=page.waitForResponse(r=>r.url().endsWith('/bridge') && r.request().postData().includes('save_connection'));
   await form.locator('[type=submit]').click();
   const response=await save;
   assert.equal(response.status(),200);
   assert.deepEqual(await response.json(),{
    port:9091,path:'/transmission/rpc',automatic:reset,mode:'basic',changed:false,
    defaults:reset?{port:9091,path:'/transmission/rpc'}:{port:19091,path:'/custom/rpc'}
   });
   await form.getByText('已保存').waitFor();
   console.log('PASS connection profile without secret echo');
  }
  const accessToken=await page.evaluate(()=>L.env.token);
  const protectedOp=await page.request.post(url+'/bridge',{data:{token:accessToken,request:{service:'save_connection',automatic:false,mode:'none',port:9091,path:'/bad\r\n'}}});
  assert.equal(protectedOp.status(),role==='root'?400:403);
  const blocked=await page.request.post(url+'/bridge',{data:{token:accessToken,request:{service:role==='viewer'?'stop':'invalid'}}});
  assert.equal(blocked.status(),403);
  if(role==='viewer') assert.equal(await page.locator('#view button').count(),1);
  else {
   const toggle=page.locator('#view button[data-action="enable"],#view button[data-action="disable"]');
   const prev=await toggle.getAttribute('data-action');
   await toggle.click();
   await page.locator('#view button[data-action="'+(prev==='enable'?'disable':'enable')+'"]').waitFor();
   await toggle.click();
   await page.locator('#view button[data-action="'+prev+'"]').waitFor();
  }
  assert.deepEqual(probes,[]);
  console.log('PASS standalone default tab, status and controls without RPC probes');
  let bridgeCalls=0;
  page.on('request',r=>{ if(r.url().endsWith('/bridge')) bridgeCalls++; });
  await hint.locator('a').click();
  if (role==='viewer') {
   await page.getByText('Managing downloads requires Transmission write access.',{exact:false}).waitFor();
   assert.equal(bridgeCalls,0);
   assert.equal(await page.locator('iframe[title="Transmission"]').count(),0);
   const token=await page.evaluate(()=>L.env.token);
   assert.ok(token);
   for (const request of [{assets:true},{id:1,jsonrpc:'2.0',method:'session_get'}]) {
    const res=await page.request.post(url+'/bridge',{data:{token,request}});
    assert.equal(res.status(),403);
   }
   return console.log('PASS read-only notice and backend protection');
  }
  const frame = page.frameLocator('iframe[title="Transmission"]');
  await frame.locator('#toolbar-open').waitFor();
  assert.equal(await page.frames().find(f=>f.url()==='about:srcdoc').evaluate(()=>self.origin),'null');
  console.log('PASS sandbox and single login');
  await page.frames().find(f=>f.url()==='about:srcdoc').evaluate(()=>{document.cookie='display-mode=compact';});
  await page.waitForFunction(()=>localStorage.getItem('luci.transmission.display-mode')==='compact');
  await page.reload();
  await frame.locator('#toolbar-open').waitFor();
  assert.match(await page.frames().find(f=>f.url()==='about:srcdoc').evaluate(()=>document.cookie),/display-mode=compact/);
  console.log('PASS isolated browser display settings');
  async function rpc(method,params={},bad=false) {
   return page.evaluate(async ({method,params,bad})=>{
    const body={token:bad?'invalid':L.env.token,request:{id:1,jsonrpc:'2.0',method,params}};
    for (let i=0;i<2;i++) {
     const r=await fetch(location.pathname.replace(/downloads$/,'bridge'),{
      method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)});
     if(r.status!==200)return r.status;
     const data=await r.json();
     if(data.status===409){body.sid=data.sid;continue;}
     return {...JSON.parse(data.body),sync:data.sync};
    }
   },{method,params,bad});
  }
  assert.equal(await rpc('session_get',{},true),403);
  assert.equal(await rpc('session_set',{rpc_enabled:false}),403);
  assert.equal(await rpc('session_close'),403);
  const initial=await rpc('session_get');
  assert.match(initial.result.version,/^4\.1/);
  assert.equal(await rpc('session_set',{script_torrent_done_enabled:true}),403);
  assert.equal(initial.result.config_dir,role==='writer'?'/tmp/tr':'/tmp/tr-basic');
  console.log('PASS backend',initial.result.config_dir);
  if(process.argv.includes('--pending') || process.argv.includes('--native')) {
   const pending=process.argv.includes('--pending');
   const result=await rpc('session_set',{speed_limit_up:pending?121:122});
   assert.deepEqual(result.sync,pending?{warning:'pending'}:{});
   console.log('PASS',pending?'pending UCI protected':'native mode unchanged');
   return;
  }
  const changed=await rpc('session_set',{download_dir:'/tmp/tr/downloads',incomplete_dir:'/tmp/tr/partial',incomplete_dir_enabled:true,lpd_enabled:false,peer_port:45124,port_forwarding_enabled:false});
  const reset=process.argv.includes('--reset');
  if(role==='writer') {
   assert.equal(changed.sync.changed,true,JSON.stringify(changed.sync));
   assert.ok(changed.sync.skipped.includes('download_dir'));
  } else if(reset) {
   assert.equal(changed.sync.remount,true,JSON.stringify(changed.sync));
   assert.deepEqual(changed.sync.skipped,[]);
  } else assert.equal(changed.sync.warning,'different');
  const dirs=(await rpc('session_get')).result;
  assert.equal(dirs.download_dir,'/tmp/tr/downloads');
  assert.equal(dirs.incomplete_dir,'/tmp/tr/partial');
  assert.equal(dirs.incomplete_dir_enabled,true);
  assert.equal(dirs.peer_port,45124);
  console.log('PASS directories and peer port');
  await rpc('session_set',{seed_ratio_limit:3,seed_ratio_limited:true});
  const ratio=(await rpc('session_get')).result;
  assert.equal(ratio.seed_ratio_limit,3);
  assert.equal(ratio.seed_ratio_limited,true);
  await rpc('session_set',{seed_ratio_limit:initial.result.seed_ratio_limit,seed_ratio_limited:initial.result.seed_ratio_limited});
  console.log('PASS share ratio round trip');
  if(reset) {
   const web=page.frames().find(f=>f.url()==='about:srcdoc');
   const res=await web.evaluate(async()=>{
    let sid='';
    for(let i=0;i<2;i++){
     const response=await fetch('../rpc',{method:'POST',headers:{'X-Transmission-Session-Id':sid},body:JSON.stringify({jsonrpc:'2.0',method:'session_set',params:{seed_ratio_limit:3.5,seed_ratio_limited:true,speed_limit_down:761,encryption:'required'}})});
     if(response.status!==409)return response.status;
     sid=response.headers.get('X-Transmission-Session-Id');
    }
   });
   assert.equal(res,204);
   const same=await rpc('session_set',{speed_limit_down:761});
   assert.equal(same.sync.changed,false,JSON.stringify(same));
   console.log('PASS stock notification semantics and unchanged value');
  }
  console.log('PASS handshake, CSRF and disallowed RPC checks');
  const name='fixture-'+Date.now()+'.bin';
  const torrent=Buffer.from('d7:comment120000:'+'x'.repeat(120000)+'4:infod6:lengthi16384e4:name'+name.length+':'+name+'12:piece lengthi16384e6:pieces20:abcdefghijklmnopqrst7:privatei1eee');
  await frame.locator('#toolbar-open').click();
  await frame.locator('input[type=file]').setInputFiles({name:name+'.torrent',mimeType:'application/x-bittorrent',buffer:torrent});
  await frame.locator('#auto-start-check').uncheck();
  await frame.getByText('Add',{exact:true}).last().click();
  await frame.getByText(name,{exact:true}).first().waitFor();
  const tasks=(await rpc('torrent_get',{fields:['id','name','status']})).result.torrents;
  const task=tasks.find(t=>t.name===name);
  assert.equal(task.status,0);
  if (process.env.LAB_SCREENSHOT)
   await page.screenshot({path:process.env.LAB_SCREENSHOT,fullPage:true});
  console.log('PASS upload private paused fixture and render torrent');
  await rpc('torrent_remove',{ids:[task.id],delete_local_data:false});
  assert.equal((await rpc('torrent_get',{ids:[task.id],fields:['id']})).result.torrents.length,0);
  const jar=await page.context().cookies(url);
  const saved=await page.evaluate(()=>L.env.token);
  if(reset) {
   const cleared=await page.request.post(url+'/bridge',{data:{token:saved,request:{service:'save_connection',automatic:true,mode:'none'}}});
   assert.equal(cleared.status(),200);
   assert.deepEqual(await cleared.json(),{port:9091,path:'/transmission/rpc',automatic:true,mode:'none',changed:false,defaults:{port:9091,path:'/transmission/rpc'}});
  }
  await page.goto(new URL('/cgi-bin/luci/admin/logout',url).href);
  const after=await page.request.post(url+'/bridge',{headers:{Cookie:jar.map(c=>c.name+'='+c.value).join('; ')},data:{token:saved,assets:true}});
  assert.equal(after.status(),403);
  console.log('PASS removal and old session denied after logout');
 } finally { await browser.close(); }
})().catch(e=>{console.error(e);process.exitCode=1});
