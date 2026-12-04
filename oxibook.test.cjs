// Run with node --test oxibook.test.cjs using Chrome or Edge.
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {spawn}=require('node:child_process');
const fs=require('node:fs/promises');
const os=require('node:os');
const path=require('node:path');
const {pathToFileURL}=require('node:url');
test('HTML reader on portrait and landscape phones',{timeout:35000},async t=>{
 const profile=await fs.mkdtemp(path.join(os.tmpdir(),'oxibook-ui-'));
 const browser=process.env.OXIBOOK_BROWSER||(process.platform==='win32'
  ?path.join(process.env['ProgramFiles(x86)']||'C:\\Program Files (x86)','Microsoft/Edge/Application/msedge.exe')
  :'google-chrome');
 const edge=spawn(browser,['--headless=new','--disable-gpu','--disable-dev-shm-usage','--disable-extensions','--no-first-run','--remote-debugging-pipe','--user-data-dir='+profile],{stdio:['ignore','ignore','ignore','pipe','pipe'],windowsHide:true});
 const stopped=new Promise(resolve=>edge.once('close',resolve));
 t.after(async()=>{edge.kill();await stopped;await fs.rm(profile,{recursive:true,force:true,maxRetries:8,retryDelay:200})});
 let count=0,pending=new Map(),buffer='';
 const fail=error=>{for(const receive of pending.values())receive({error});pending.clear()};
 edge.once('error',fail);
 edge.once('exit',code=>fail(Error('Browser exited with status '+code)));
 edge.stdio[3].on('error',fail);
 edge.stdio[4].setEncoding('utf8');
 edge.stdio[4].on('data',s=>{buffer+=s;let n;while((n=buffer.indexOf('\0'))>=0){const msg=JSON.parse(buffer.slice(0,n));buffer=buffer.slice(n+1);const cb=pending.get(msg.id);if(cb){pending.delete(msg.id);cb(msg)}}});
 const call=(method,params={},sessionId)=>new Promise((resolve,reject)=>{const id=++count;pending.set(id,m=>m.error?reject(Error(m.error.message)):resolve(m.result));edge.stdio[3].write(JSON.stringify({method,params,id,sessionId})+'\0')});
 const {targetId}=await call('Target.createTarget',{url:'about:blank'});
 const {sessionId}=await call('Target.attachToTarget',{targetId,flatten:true});
 const api=(m,p)=>call(m,p,sessionId);
 const js=async expression=>{const r=await api('Runtime.evaluate',{expression,returnByValue:true});if(r.exceptionDetails)throw Error(r.exceptionDetails.exception?.description);return r.result.value};
 const click=selector=>js('document.querySelector('+JSON.stringify(selector)+').click()');
 const act=a=>click('[data-act="'+a+'"]');
 const go=p=>js('go('+JSON.stringify(p)+')');
 await api('Page.navigate',{url:pathToFileURL(path.join(__dirname,'oxibook.html')).href});
 for(let i=0;i<100&&!(await js("typeof db==='object'"));i++)await new Promise(r=>setTimeout(r,50));
 for(const [width,height] of [[390,844],[844,390],[320,568]]){
  await api('Emulation.setDeviceMetricsOverride',{width,height,deviceScaleFactor:1,mobile:true});
  for(const p of ['library','book','reader','journal','map','saves','settings','cheat']){
   await go(p);assert.equal(await js('main.scrollWidth<=main.clientWidth+1'),true,p+' overflow '+width);
  }
 }
 await go('reader');await act('choose:train');assert.equal(await js('dlg.open'),true);await act('cancel');
 await act('choose:archive');await act('choose:hall');await act('choose:keeper');await act('choose:hall');await act('choose:train');await act('choose:letter');
 const old=await js('JSON.stringify(run())');await act('fork:0');await act('branch:0');await act('choose:train');await act('depart');await act('choose:river');
 assert.equal(await js('JSON.stringify(db.runs[0])'),old);assert.equal(await js('tail().id'),'river');
 await go('saves');await act('mark');await act('bookmark');await act('run:2');assert.equal(await js('db.active'),3);
 await go('cheat');await js("document.querySelector('#trust').value=4");await act('edit');assert.equal(await js('tail().state.trust'),4);
 // Check every node and every typed combination available in the cheat menu.
 assert.equal(await js("Object.keys(scenes).every(id=>[false,true].every(ticket=>[false,true].every(keeper=>[0,1,2,3,4,5].every(trust=>{const queue=[id],seen=new Set();while(queue.length){const pos=queue.pop();if(end(pos))return true;if(seen.has(pos))continue;seen.add(pos);queue.push(...options(step(pos,'',{ticket,keeper,trust})).map(o=>o[0]))}return false}))))"),true);
});
