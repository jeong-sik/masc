const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const vm=require('node:vm');
const test=require('node:test');
// The production watcher and the production read filter, unchanged.
const peer=fs.readFileSync(path.join(__dirname,'../lib/browser_ego_peer.ml'),'utf8');
const watcher=peer.split('let download_watch = {js|')[1].split('|js}')[0];
const filter=peer.match(/rows: registry\.rows\.filter\((row => [^)]*\))\)\}\}\);/)[1];
const tick=()=>new Promise(resolve=>setImmediate(resolve));
// A Page whose waits the test settles one by one, as ego's events would.
function page(label){
 const waits={download:[],popup:[]};
 return {label,waits,
  waitForEvent(event){return new Promise((resolve,reject)=>waits[event].push({resolve,reject}));}};
}
function download(url){return {url:()=>url,suggestedFilename:()=>'report.csv',
 saveAs:async()=>{},failure:async()=>null,delete:async()=>{}};}
function load(){
 const context={crypto:require('node:crypto'),args:{downloads:'/downloads'}};
 vm.runInNewContext(watcher+'\nglobalThis.watchDownloads=watchDownloads;',context);
 const read=label=>vm.runInNewContext('globalThis.mascDownloads.rows.filter('+filter+')',{...context,args:{label}});
 return {context,read};
}
test('a popup handed over by the watched page gets its own download wait and its rows reach the opener',async()=>{
 const {context,read}=load(),opener=page('p1'),popup=page('p2');
 context.watchDownloads(opener,'p1');await tick();
 assert.equal(opener.waits.popup.length,1);assert.equal(opener.waits.download.length,1);
 opener.waits.popup.shift().resolve(popup);await tick();
 assert.equal(popup.waits.download.length,1,'the popup is watched once ego hands it over');
 assert.equal(popup.waits.popup.length,1,'its own popups are watched too');
 assert.equal(opener.waits.popup.length,1,'the opener keeps waiting for its next popup');
 popup.waits.download.shift().resolve(download('https://fixture.test/report.csv'));await tick();await tick();
 const [row]=context.mascDownloads.rows;
 assert.equal(row.label,'p2');assert.deepEqual([...row.openers],['p1']);assert.equal(row.state,'completed');
 assert.deepEqual(Array.from(read('p1'),r=>r.id),[row.id],'the opener lists it after the popup closed');
 assert.deepEqual(Array.from(read('p2'),r=>r.id),[row.id]);
 assert.equal(read('p3').length,0);
});
test('a page watched again arms no second wait, and a failed popup wait lets the next step arm it again',async()=>{
 const {context}=load(),opener=page('p1');
 context.watchDownloads(opener,'p1');context.watchDownloads(opener,'p1');await tick();
 assert.equal(opener.waits.popup.length,1);assert.equal(opener.waits.download.length,1);
 opener.waits.popup.shift().reject(Error('No target with given id found'));await tick();
 assert.equal(context.mascDownloads.popupsWatched.has('p1'),false);
 context.watchDownloads(opener,'p1');await tick();
 assert.equal(opener.waits.popup.length,1,'the popup wait is armed again');
 assert.equal(opener.waits.download.length,1,'the live download wait is not doubled');
});
test('a popup watched again by its own step keeps the pages that opened it',async()=>{
 const {context,read}=load(),opener=page('p1'),popup=page('p2');
 context.watchDownloads(opener,'p1');await tick();
 opener.waits.popup.shift().resolve(popup);await tick();
 popup.waits.download.shift().reject(Error('Target crashed'));await tick();
 context.watchDownloads(popup,'p2');await tick();
 popup.waits.download.shift().resolve(download('https://fixture.test/report.csv'));await tick();await tick();
 const [row]=context.mascDownloads.rows;
 assert.deepEqual([...row.openers],['p1']);
 assert.deepEqual(Array.from(read('p1'),r=>r.id),[row.id]);
});
test('a popup its own step watched before the opener handed it over still names the opener',async()=>{
 const {context,read}=load(),opener=page('p1'),popup=page('p2');
 context.watchDownloads(opener,'p1');context.watchDownloads(popup,'p2');await tick();
 opener.waits.popup.shift().resolve(popup);await tick();
 assert.equal(popup.waits.download.length,1,'the handover arms no second wait');
 popup.waits.download.shift().resolve(download('https://fixture.test/report.csv'));await tick();await tick();
 const [row]=context.mascDownloads.rows;
 assert.deepEqual([...row.openers],['p1']);
 assert.deepEqual(Array.from(read('p1'),r=>r.id),[row.id]);
});
test('a popup without a label is not watched',async()=>{
 const {context}=load(),opener=page('p1'),unlabelled=page(undefined);
 context.watchDownloads(opener,'p1');await tick();
 opener.waits.popup.shift().resolve(unlabelled);await tick();
 assert.equal(unlabelled.waits.download.length,0);assert.equal(opener.waits.popup.length,1);
});
